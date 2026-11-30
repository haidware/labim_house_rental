import hashlib
import json
import logging
import math
import mimetypes
import os
import re
import secrets
from datetime import timedelta
from functools import wraps
from pathlib import Path
from urllib.parse import parse_qsl, urlencode, urlsplit, urlunsplit
from uuid import uuid4

from django.conf import settings
from django.contrib import messages
from django.middleware.csrf import get_token
from django.http import FileResponse, Http404, JsonResponse
from django.shortcuts import redirect, render
from django.template.defaultfilters import slugify
from django.urls import reverse
from django.utils.http import url_has_allowed_host_and_scheme
from django.utils import timezone
from django.views.decorators.cache import never_cache
from django.views.decorators.csrf import ensure_csrf_cookie
from django.views.decorators.http import require_GET, require_POST
import httpx
from httpx import HTTPError
from postgrest.exceptions import APIError
from storage3.exceptions import StorageException
from supabase_auth.errors import AuthApiError

from .api_forms import (
    OwnerAccountRequestForm,
    OwnerListingForm,
    PropertyListingRequestForm,
    StaffRentalListingForm,
    StaffLoginForm,
)
from .models import InspectionRequest, OwnerProfile, RentalListing
from .supabase_api import (
    admin_client,
    auth_client,
    delete_row,
    insert,
    listing_by_slug,
    listing_traffic,
    owner_listings,
    owner_names_for_listings,
    owner_profile,
    public_listings,
    record_listing_view,
    row_by_id,
    rows,
    update,
    upload_listing_photo,
    upload_listing_video,
)
from .forms import PublicInspectionPaymentForm, PublicInspectionRequestForm
from .upload_limits import (
    MAX_LISTING_PHOTOS,
    MAX_LISTING_VIDEO_DURATION_SECONDS,
    MAX_LISTING_VIDEO_SIZE_BYTES,
)


logger = logging.getLogger(__name__)

INSPECTION_FEE_KOBO = 5_000 * 100
LEGACY_INSPECTION_FEE_KOBO = 50_000 * 100
VALID_INSPECTION_PAYMENT_AMOUNTS_KOBO = {
    INSPECTION_FEE_KOBO,
    LEGACY_INSPECTION_FEE_KOBO,
}
INSPECTION_PAYMENT_REFERENCE_PATTERN = re.compile(r"^NRINS-[a-f0-9]{32}$")
PAYSTACK_API_BASE = "https://api.paystack.co"


class PaystackGatewayUnavailable(Exception):
    pass


class PaystackPaymentNotConfirmed(Exception):
    pass


class PaystackPaymentMismatch(Exception):
    pass


def _paystack_api_request(method, path, *, payload=None):
    if not settings.PAYSTACK_SECRET_KEY:
        logger.error("PAYSTACK_SECRET_KEY is not configured.")
        raise PaystackGatewayUnavailable
    try:
        response = httpx.request(
            method,
            f"{PAYSTACK_API_BASE}/{path.lstrip('/')}",
            headers={
                "Authorization": f"Bearer {settings.PAYSTACK_SECRET_KEY}",
                "Content-Type": "application/json",
            },
            json=payload,
            timeout=15,
        )
        response.raise_for_status()
        body = response.json()
    except (HTTPError, ValueError):
        logger.exception("Paystack API request failed.")
        raise PaystackGatewayUnavailable from None
    if not isinstance(body, dict) or not body.get("status"):
        logger.error("Paystack returned an unsuccessful API response.")
        raise PaystackGatewayUnavailable
    data = body.get("data")
    if not isinstance(data, dict):
        logger.error("Paystack returned an invalid transaction response.")
        raise PaystackGatewayUnavailable
    return data


def _inspection_listing(slug):
    listing = listing_by_slug(slug, published_only=True)
    if (
        not listing
        or listing.get("category")
        not in (RentalListing.Category.HOME, RentalListing.Category.LAND)
        or listing.get("transaction_type")
        not in (
            RentalListing.TransactionType.RENT,
            RentalListing.TransactionType.SALE,
        )
    ):
        raise Http404
    return listing


def _inspection_listing_has_landlord_whatsapp(listing):
    whatsapp_number = "".join(
        character
        for character in (listing.get("landlord_whatsapp") or "")
        if character.isdigit()
    )
    return 8 <= len(whatsapp_number) <= 15


def _verified_inspection_payment(reference, email, listing):
    if not INSPECTION_PAYMENT_REFERENCE_PATTERN.fullmatch(reference):
        raise PaystackPaymentMismatch
    try:
        data = _paystack_api_request(
            "GET",
            f"transaction/verify/{reference}",
        )
    except PaystackGatewayUnavailable:
        raise
    if data.get("status") != "success":
        raise PaystackPaymentNotConfirmed

    metadata = data.get("metadata") or {}
    if isinstance(metadata, str):
        try:
            metadata = json.loads(metadata)
        except json.JSONDecodeError:
            metadata = {}
    customer = data.get("customer") or {}
    if (
        data.get("reference") != reference
        or data.get("amount") not in VALID_INSPECTION_PAYMENT_AMOUNTS_KOBO
        or data.get("currency") != "NGN"
        or not isinstance(customer, dict)
        or not str(customer.get("email", "")).strip()
        or (
            email
            and str(customer.get("email", "")).casefold() != email.casefold()
        )
        or not isinstance(metadata, dict)
        or str(metadata.get("listing_id")) != str(listing["id"])
        or metadata.get("listing_slug") != listing["slug"]
        or metadata.get("purpose") != "inspection_request"
    ):
        raise PaystackPaymentMismatch
    return data


LISTING_STATUS_LABELS = dict(RentalListing.PublicationStatus.choices)
INSPECTION_STATUS_LABELS = dict((
    ("new", "New"),
    ("contacted", "Contacted"),
    ("scheduled", "Scheduled"),
    ("completed", "Completed"),
    ("cancelled", "Cancelled"),
))
REFUND_STATUS_LABELS = dict(InspectionRequest.RefundStatus.choices)
OWNER_STATUS_LABELS = dict(OwnerProfile.AccountStatus.choices)
PROPERTY_REQUEST_STATUS_LABELS = {
    "new": "New request",
    "contacted": "Owner contacted",
    "visit_scheduled": "Visit scheduled",
    "verified": "Property verified",
    "declined": "Not proceeding",
}


def _listing_context(record):
    if not record:
        return None
    from types import SimpleNamespace

    values = dict(record)
    photos = values.pop("photos", [])
    values.pop("primary_photo", None)
    values.pop("monthly_rent", None)
    primary_photo = None
    if photos:
        image_url = photos[0].get("image", "")
        primary_photo = SimpleNamespace(
            image=SimpleNamespace(url=image_url),
            caption=photos[0].get("caption", ""),
        )
    annual_rent = record.get("annual_rent") or 0
    return SimpleNamespace(
        **values,
        primary_photo=primary_photo,
        monthly_rent=(annual_rent + 11) // 12,
    )


def _owner_session_id(request):
    return request.session.get("rental_owner_id")


def _staff_required(view):
    @wraps(view)
    def wrapped(request, *args, **kwargs):
        if not request.session.get("rental_staff_authenticated"):
            return redirect(f"{reverse('accounts:login')}?next={request.path}")
        return view(request, *args, **kwargs)

    return wrapped


def _approved_owner(request):
    owner_id = _owner_session_id(request)
    if not owner_id:
        return None
    profile = owner_profile(owner_id)
    if not profile or profile.get("status") != OwnerProfile.AccountStatus.APPROVED:
        request.session.pop("rental_owner_id", None)
        request.session.pop("rental_owner_email", None)
        return None
    return profile


def _owner_required(view):
    @wraps(view)
    def wrapped(request, *args, **kwargs):
        profile = _approved_owner(request)
        if not profile:
            return redirect(f"{reverse('accounts:login')}?next={request.path}")
        request.rental_owner_profile = profile
        return view(request, *args, **kwargs)

    return wrapped


def home(request, slug=None):
    flutter_index = settings.FLUTTER_WEB_BUILD_DIRECTORY / "index.html"
    if flutter_index.is_file():
        response = FileResponse(flutter_index.open("rb"), content_type="text/html")
        response["Cache-Control"] = "no-cache"
        return response
    if settings.IS_PRODUCTION:
        logger.error("Flutter web build is missing: %s", flutter_index)
        return JsonResponse(
            {"error": "The rental website is temporarily unavailable."},
            status=503,
        )
    return _render_public_home(request)


def flutter_asset(request, asset):
    build_directory = settings.FLUTTER_WEB_BUILD_DIRECTORY.resolve()
    asset_path = (build_directory / asset).resolve()
    try:
        if os.path.commonpath(
            (str(build_directory), str(asset_path))
        ) != str(build_directory):
            raise Http404
    except ValueError as error:
        raise Http404 from error
    if not asset_path.is_file():
        raise Http404
    content_type = (
        "application/wasm"
        if asset_path.suffix == ".wasm"
        else mimetypes.guess_type(asset_path.name)[0]
    )
    response = FileResponse(
        asset_path.open("rb"),
        content_type=content_type or "application/octet-stream",
    )
    response["Cache-Control"] = (
        "no-cache" if asset_path.suffix == ".js" else "public, max-age=3600"
    )
    return response


@require_GET
@ensure_csrf_cookie
def public_api_csrf_token(request):
    return JsonResponse({"csrf_token": get_token(request)})


@require_GET
@ensure_csrf_cookie
def public_api_listings(request):
    category = request.GET.get("category", RentalListing.Category.HOME)
    transaction_type = request.GET.get("transaction_type", "")
    allowed_categories = {choice for choice, _ in RentalListing.Category.choices}
    allowed_transactions = {
        choice for choice, _ in RentalListing.TransactionType.choices
    }
    if category not in allowed_categories:
        return JsonResponse({"error": "Choose a valid property category."}, status=400)
    if category == RentalListing.Category.HOME:
        transaction_type = RentalListing.TransactionType.RENT
    elif transaction_type not in {"", "all", *allowed_transactions}:
        return JsonResponse({"error": "Choose a valid listing type."}, status=400)

    try:
        listings = public_listings(
            category=category,
            transaction_type=(
                transaction_type
                if transaction_type in allowed_transactions
                else None
            ),
        )
        owner_names = owner_names_for_listings(
            listing.get("owner_auth_id") for listing in listings
        )
    except (APIError, HTTPError):
        logger.exception("Could not load public rental listings and owner names.")
        return JsonResponse(
            {"error": "Listings are temporarily unavailable. Please try again."},
            status=503,
        )

    cities = sorted({
        listing.get("city", "")
        for listing in listings
        if listing.get("city")
    })
    location = request.GET.get("location", "").strip().casefold()
    city = request.GET.get("city", "").strip().casefold()
    budget = request.GET.get("budget", "").strip()
    if category == RentalListing.Category.LAND:
        budget_options = {
            "30000",
            "50000",
            "100000",
            "250000",
            "500000",
            "1000000",
            "5000000",
            "10000000",
            "25000000",
            "50000000",
            "100000000",
            "250000000",
            "500000000",
        }
    else:
        budget_options = {"30000", "50000", "100000", "250000", "500000"}
    max_price = int(budget) if budget in budget_options else None
    if location:
        listings = [
            listing for listing in listings
            if location in " ".join(
                str(listing.get(field) or "")
                for field in ("address", "city", "state")
            ).casefold()
        ]
    if city:
        listings = [
            listing for listing in listings
            if str(listing.get("city") or "").casefold() == city
        ]
    if max_price is not None:
        listings = [
            listing for listing in listings
            if (
                (
                    ((listing.get("annual_rent") or 0) + 11) // 12
                    if listing.get("transaction_type")
                    == RentalListing.TransactionType.RENT
                    else listing.get("sale_price") or 0
                )
                <= max_price
            )
        ]

    return JsonResponse({
        "csrf_token": get_token(request),
        "listings": [
            {
                "id": listing.get("id"),
                "slug": listing.get("slug", ""),
                "title": listing.get("title", ""),
                "owner_name": owner_names.get(
                    str(listing.get("owner_auth_id") or ""),
                    listing.get("landlord_name") or listing.get("owner_name") or "",
                ),
                "description": listing.get("description", ""),
                "address": listing.get("address", ""),
                "city": listing.get("city", ""),
                "state": listing.get("state", ""),
                "property_type": listing.get("property_type", ""),
                "category": listing.get("category", category),
                "transaction_type": listing.get("transaction_type", "rent"),
                "bedrooms": listing.get("bedrooms", 0),
                "bathrooms": listing.get("bathrooms", 0),
                "annual_rent": listing.get("annual_rent") or 0,
                "sale_price": listing.get("sale_price") or 0,
                "video_url": listing.get("video_url") or "",
                "monthly_rent": (
                    (listing.get("annual_rent") or 0) + 11
                ) // 12,
                "photos": [
                    {
                        "image": photo.get("image", ""),
                        "caption": photo.get("caption", ""),
                    }
                    for photo in listing.get("photos", [])
                    if photo.get("image")
                ],
            }
            for listing in listings
        ],
        "cities": cities,
        "listing_count": len(listings),
    })


def _json_payload(request):
    try:
        payload = json.loads(request.body)
    except (json.JSONDecodeError, UnicodeDecodeError):
        return None
    return payload if isinstance(payload, dict) else None


def _form_errors(form):
    return {
        field: [str(error) for error in errors]
        for field, errors in form.errors.items()
    }


@require_POST
def public_api_listing_view(request, slug):
    try:
        listing = listing_by_slug(slug, published_only=True)
        if not listing:
            return JsonResponse(
                {"error": "This listing is not available."},
                status=404,
            )
        if request.session.get("rental_staff_authenticated"):
            return JsonResponse({"recorded": False, "reason": "staff"})

        visitor_id = request.COOKIES.get("naijarooms_visitor", "")
        set_visitor_cookie = not re.fullmatch(r"[a-f0-9]{64}", visitor_id)
        if set_visitor_cookie:
            visitor_id = secrets.token_hex(32)
        visitor_hash = hashlib.sha256(visitor_id.encode("ascii")).hexdigest()
        record_listing_view(listing["id"], visitor_hash)
    except (APIError, HTTPError):
        logger.exception("Could not record a view for rental listing %s.", slug)
        return JsonResponse(
            {"error": "The listing view could not be recorded."},
            status=503,
        )

    response = JsonResponse({"recorded": True})
    if set_visitor_cookie:
        response.set_cookie(
            "naijarooms_visitor",
            visitor_id,
            max_age=60 * 60 * 24 * 365,
            path="/",
            secure=not settings.DEBUG,
            httponly=True,
            samesite="Lax",
        )
    return response


@require_POST
def public_api_property_request(request):
    payload = _json_payload(request)
    if payload is None:
        return JsonResponse({"error": "Send the request as a JSON object."}, status=400)
    form = PropertyListingRequestForm(data=payload)
    if not form.is_valid():
        return JsonResponse(
            {"error": "Check the property details and try again.", "errors": _form_errors(form)},
            status=400,
        )

    values = {
        key: form.cleaned_data[key]
        for key in ("owner_name", "phone", "property_type", "address")
    }
    values.update({
        "terms_accepted": True,
        "terms_accepted_at": timezone.now().isoformat(),
        "status": "new",
        "staff_notes": "",
    })
    whatsapp_number = "".join(
        character
        for character in settings.RENTAL_ADMIN_WHATSAPP
        if character.isdigit()
    )
    if not 8 <= len(whatsapp_number) <= 15:
        logger.error("RENTAL_ADMIN_WHATSAPP is not configured with a valid number.")
        return JsonResponse(
            {"error": "WhatsApp contact is temporarily unavailable. Please try again."},
            status=503,
        )
    try:
        insert("rental_property_listing_requests", values)
    except APIError:
        logger.exception("Could not save property listing request.")
        return JsonResponse(
            {"error": "Your request could not be sent right now. Please try again."},
            status=503,
        )
    message = "\n".join((
        "Property listing request",
        f"Owner: {values['owner_name']}",
        f"Phone: {values['phone']}",
        f"Property type: {dict(form.fields['property_type'].choices)[values['property_type']]}",
        f"Address: {values['address']}",
    ))
    whatsapp_url = (
        f"https://wa.me/{whatsapp_number}?{urlencode({'text': message})}"
    )
    return JsonResponse(
        {
            "message": (
                "Your request was saved. Review and send it to the NaijaRooms admin "
                "in WhatsApp."
            ),
            "whatsapp_url": whatsapp_url,
        },
        status=201,
    )


@require_POST
def public_api_inspection_payment_initialize(request, slug):
    payload = _json_payload(request)
    if payload is None:
        return JsonResponse({"error": "Send the payment details as JSON."}, status=400)
    form = PublicInspectionPaymentForm(data=payload)
    if not form.is_valid():
        return JsonResponse(
            {
                "error": "Enter a valid email address to continue to Paystack.",
                "errors": _form_errors(form),
            },
            status=400,
        )
    listing = _inspection_listing(slug)
    if not _inspection_listing_has_landlord_whatsapp(listing):
        return JsonResponse(
            {
                "error": (
                    "The landlord WhatsApp number is not configured for this "
                    "listing. Please contact NaijaRooms."
                )
            },
            status=503,
        )

    reference = f"NRINS-{uuid4().hex}"
    callback_parts = urlsplit(settings.PAYSTACK_CALLBACK_URL)
    callback_query = dict(parse_qsl(callback_parts.query, keep_blank_values=True))
    callback_query.update({
        "inspection_payment": "1",
        "inspection_listing": listing["slug"],
        "inspection_category": listing.get("category", "home"),
    })
    payment_payload = {
        "email": form.cleaned_data["email"],
        "amount": INSPECTION_FEE_KOBO,
        "currency": "NGN",
        "reference": reference,
        "callback_url": urlunsplit((
            callback_parts.scheme,
            callback_parts.netloc,
            callback_parts.path,
            urlencode(callback_query),
            callback_parts.fragment,
        )),
        "metadata": {
            "purpose": "inspection_request",
            "listing_id": str(listing["id"]),
            "listing_slug": listing["slug"],
        },
    }
    try:
        payment = _paystack_api_request(
            "POST",
            "transaction/initialize",
            payload=payment_payload,
        )
    except PaystackGatewayUnavailable:
        return JsonResponse(
            {"error": "Paystack is temporarily unavailable. Please try again."},
            status=503,
        )
    authorization_url = payment.get("authorization_url", "")
    parsed_url = urlsplit(authorization_url)
    if (
        parsed_url.scheme != "https"
        or parsed_url.hostname != "checkout.paystack.com"
        or payment.get("reference") != reference
    ):
        logger.error("Paystack returned an invalid inspection checkout URL.")
        return JsonResponse(
            {"error": "Paystack could not start this payment. Please try again."},
            status=502,
        )
    return JsonResponse(
        {
            "authorization_url": authorization_url,
            "reference": reference,
            "amount_kobo": INSPECTION_FEE_KOBO,
            "currency": "NGN",
        },
        status=201,
    )


@require_POST
def public_api_inspection_payment_verify(request, slug):
    payload = _json_payload(request)
    if payload is None:
        return JsonResponse({"error": "Send the payment details as JSON."}, status=400)
    form = PublicInspectionPaymentForm(data=payload)
    reference = str(payload.get("reference", "")).strip()
    email = str(payload.get("email", "")).strip()
    if (email and not form.is_valid()) or not reference:
        return JsonResponse(
            {"error": "Enter the checkout email and payment reference."},
            status=400,
        )
    listing = _inspection_listing(slug)
    if not _inspection_listing_has_landlord_whatsapp(listing):
        return JsonResponse(
            {"error": "The landlord WhatsApp number is unavailable for this listing."},
            status=503,
        )
    try:
        payment = _verified_inspection_payment(
            reference,
            email or None,
            listing,
        )
    except PaystackPaymentNotConfirmed:
        return JsonResponse(
            {
                "error": (
                    "Paystack has not confirmed this payment yet. Complete "
                    "checkout, then verify again."
                )
            },
            status=402,
        )
    except PaystackPaymentMismatch:
        return JsonResponse(
            {
                "error": (
                    "This payment does not match the listing and email. "
                    "Please complete a new checkout."
                )
            },
            status=400,
        )
    except PaystackGatewayUnavailable:
        return JsonResponse(
            {"error": "Paystack verification is temporarily unavailable."},
            status=503,
        )
    customer_email = str((payment.get("customer") or {}).get("email", "")).strip()
    if not PublicInspectionPaymentForm(data={"email": customer_email}).is_valid():
        return JsonResponse(
            {"error": "Paystack did not return a valid payment email."},
            status=400,
        )
    return JsonResponse({
        "verified": True,
        "reference": reference,
        "email": customer_email,
    })


@require_POST
def public_api_inspection_request(request, slug):
    payload = _json_payload(request)
    if payload is None:
        return JsonResponse({"error": "Send the request as a JSON object."}, status=400)
    listing = listing_by_slug(slug, published_only=True)
    if (
        not listing
        or listing.get("category")
        not in (RentalListing.Category.HOME, RentalListing.Category.LAND)
        or listing.get("transaction_type")
        not in (
            RentalListing.TransactionType.RENT,
            RentalListing.TransactionType.SALE,
        )
    ):
        raise Http404

    form = PublicInspectionRequestForm(data=payload)
    if not form.is_valid():
        return JsonResponse(
            {
                "error": "Check your contact details and inspection date, then try again.",
                "errors": _form_errors(form),
            },
            status=400,
        )
    whatsapp_number = (listing.get("landlord_whatsapp") or "").strip()
    if not whatsapp_number:
        return JsonResponse(
            {
                "error": (
                    "The landlord WhatsApp number is not configured for this "
                    "listing. Please contact NaijaRooms."
                )
            },
            status=503,
        )
    payment_reference = str(payload.get("payment_reference", "")).strip()
    if not payment_reference:
        return JsonResponse(
            {"error": "Pay the inspection fee before submitting this request."},
            status=402,
        )
    try:
        payment = _verified_inspection_payment(
            payment_reference,
            form.cleaned_data["email"],
            listing,
        )
    except PaystackPaymentNotConfirmed:
        return JsonResponse(
            {"error": "Paystack has not confirmed this payment. Verify it and try again."},
            status=402,
        )
    except PaystackPaymentMismatch:
        return JsonResponse(
            {"error": "This payment does not match the listing and email."},
            status=400,
        )
    except PaystackGatewayUnavailable:
        return JsonResponse(
            {"error": "Paystack verification is temporarily unavailable."},
            status=503,
        )
    values = {
        key: form.cleaned_data[key]
        for key in ("guest_name", "email", "phone", "preferred_date", "message")
    }
    if values["preferred_date"]:
        values["preferred_date"] = values["preferred_date"].isoformat()
    values.update({
        "listing_id": listing["id"],
        "status": "new",
        "staff_notes": "",
        "payment_reference": payment_reference,
        "payment_amount_kobo": payment["amount"],
        "payment_currency": "NGN",
    })
    try:
        insert("rental_inspection_requests", values)
    except APIError as error:
        logger.exception("Could not save public rental inspection request.")
        if getattr(error, "code", None) == "23505":
            return JsonResponse(
                {"error": "This Paystack payment has already been used."},
                status=409,
            )
        return JsonResponse(
            {"error": "Your viewing request could not be sent right now. Please try again."},
            status=503,
        )
    return JsonResponse(
        {
            "message": (
                "Your inspection request was saved. Continue in WhatsApp "
                "to review and send it to the landlord."
            ),
            "whatsapp_number": whatsapp_number,
        },
        status=201,
    )


def _render_public_home(request, *, inspection_form=None, inspection_listing=None):
    listings = public_listings()
    cities = sorted({listing.get("city", "") for listing in listings if listing.get("city")})
    location = request.GET.get("location", "").strip()
    city = request.GET.get("city", "").strip()
    budget = request.GET.get("budget", "").strip()
    budget_options = {"30000", "50000", "100000", "250000", "500000"}
    if location:
        needle = location.casefold()
        listings = [
            listing for listing in listings
            if needle in " ".join(
                (listing.get("address", ""), listing.get("city", ""), listing.get("state", ""))
            ).casefold()
        ]
    if city:
        listings = [
            listing for listing in listings
            if listing.get("city", "").casefold() == city.casefold()
        ]
    if budget in budget_options:
        max_annual_rent = int(budget) * 12
        listings = [
            listing for listing in listings
            if (listing.get("annual_rent") or 0) <= max_annual_rent
        ]
    else:
        budget = ""

    return render(
        request,
        "rentals/home.html",
        {
            "listings": [_listing_context(item) for item in listings],
            "listing_count": len(listings),
            "cities": cities,
            "location_filter": location,
            "city_filter": city,
            "budget_filter": budget,
            "inspection_form": inspection_form or PublicInspectionRequestForm(),
            "inspection_listing": _listing_context(inspection_listing),
        },
    )


@require_POST
def public_inspection_request(request, slug):
    listing = listing_by_slug(slug, published_only=True)
    if (
        not listing
        or listing.get("category") != RentalListing.Category.HOME
        or listing.get("transaction_type") != RentalListing.TransactionType.RENT
    ):
        raise Http404
    form = PublicInspectionRequestForm(request.POST)
    if form.is_valid():
        values = {
            key: form.cleaned_data[key]
            for key in ("guest_name", "email", "phone", "preferred_date", "message")
        }
        if values["preferred_date"]:
            values["preferred_date"] = values["preferred_date"].isoformat()
        values["listing_id"] = listing["id"]
        values["status"] = "new"
        values["staff_notes"] = ""
        try:
            insert("rental_inspection_requests", values)
        except APIError:
            logger.exception("Could not save public rental inspection request.")
            form.add_error(
                None,
                "Your viewing request could not be sent right now. Please try again.",
            )
            return _render_public_home(
                request,
                inspection_form=form,
                inspection_listing=listing,
            )
        messages.success(
            request,
            "Your viewing request has been sent to NaijaRooms. Our team will contact you.",
        )
        return redirect(f"{reverse('home')}#listings")

    return _render_public_home(
        request,
        inspection_form=form,
        inspection_listing=listing,
    )


def property_listing_request(request):
    form = PropertyListingRequestForm(request.POST or None)
    if request.method == "POST" and form.is_valid():
        values = {
            key: form.cleaned_data[key]
            for key in ("owner_name", "phone", "property_type", "address")
        }
        values.update(
            {
                "terms_accepted": True,
                "terms_accepted_at": timezone.now().isoformat(),
                "status": "new",
                "staff_notes": "",
            }
        )
        try:
            insert("rental_property_listing_requests", values)
        except APIError:
            logger.exception("Could not save home rental request.")
            form.add_error(
                None,
                "Your request could not be sent right now. Please try again.",
            )
        else:
            return redirect("property_listing_request_submitted")
    return render(request, "rentals/property_request.html", {"form": form})


def property_listing_request_submitted(request):
    return render(request, "rentals/property_request_submitted.html")


def owner_account_request(request):
    if request.session.get("rental_staff_authenticated") or _owner_session_id(request):
        return redirect("dashboard")
    if request.GET.get("owner_type") == OwnerProfile.OwnerType.HOME:
        return redirect("property_listing_request")
    form = OwnerAccountRequestForm(request.POST or None)
    if request.method == "POST" and form.is_valid():
        data = form.cleaned_data
        try:
            response = auth_client().auth.sign_up(
                {
                    "email": data["email"],
                    "password": data["password1"],
                    "options": {
                        "data": {
                            "app_role": "rental_owner",
                            "username": data["username"],
                            "first_name": data["first_name"],
                            "last_name": data["last_name"],
                            "owner_type": data["owner_type"],
                            "phone": data["phone"],
                        }
                    },
                }
            )
            if not response.user:
                form.add_error(
                    None,
                    "We could not submit your account request right now. Please try again later.",
                )
                return render(request, "rentals/owner_request.html", {"form": form})
        except (AuthApiError, APIError):
            logger.exception("Could not create rental owner account request.")
            form.add_error(
                None,
                "We could not submit your account request right now. Please try again later.",
            )
        else:
            return render(request, "rentals/owner_request_submitted.html")
    return render(request, "rentals/owner_request.html", {"form": form})


def login(request):
    form = StaffLoginForm(request.POST or None)
    if request.method == "POST" and form.is_valid():
        username = form.cleaned_data["username"]
        password = form.cleaned_data["password"]
        if (
            secrets.compare_digest(username, settings.RENTAL_STAFF_USERNAME)
            and secrets.compare_digest(password, settings.RENTAL_STAFF_PASSWORD)
        ):
            request.session.flush()
            request.session["rental_staff_authenticated"] = True
            next_url = request.POST.get("next", "")
            if url_has_allowed_host_and_scheme(
                next_url,
                allowed_hosts={request.get_host()},
                require_https=request.is_secure(),
            ):
                return redirect(next_url)
            return redirect("dashboard")

        try:
            response = auth_client().auth.sign_in_with_password(
                {"email": username, "password": password}
            )
            profile = owner_profile(response.user.id)
        except AuthApiError:
            profile = None
        except APIError:
            logger.exception("Supabase owner sign-in lookup failed.")
            form.add_error(None, "Sign-in is temporarily unavailable. Please try again.")
            return render(
                request,
                "rentals/login.html",
                {"form": form, "next": request.POST.get("next", "")},
            )
        if profile and profile.get("status") == OwnerProfile.AccountStatus.APPROVED:
            request.session.flush()
            request.session["rental_owner_id"] = str(response.user.id)
            request.session["rental_owner_email"] = response.user.email
            return redirect("dashboard")
        form.add_error(
            None,
            "Sign-in failed. Check your details or contact NaijaRooms if your owner account is awaiting approval.",
        )
    return render(
        request,
        "rentals/login.html",
        {"form": form, "next": request.GET.get("next", "")},
    )


@require_POST
def logout(request):
    request.session.flush()
    return redirect("home")


def dashboard(request):
    if request.session.get("rental_staff_authenticated"):
        return staff_dashboard(request)
    profile = _approved_owner(request)
    if profile:
        return owner_dashboard(request, profile)
    return redirect("accounts:login")


@never_cache
@_staff_required
def staff_dashboard(request):
    listings = rows("rental_listings")
    property_requests = rows("rental_property_listing_requests")
    inspections = rows("rental_inspection_requests")
    owners = rows("rental_api_owner_profiles")
    listing_by_id = {item["id"]: item for item in listings}
    for inspection in inspections:
        inspection["listing"] = listing_by_id.get(inspection.get("listing_id"), {})
        inspection["status_display"] = INSPECTION_STATUS_LABELS.get(
            inspection.get("status"), inspection.get("status", "")
        )
    context = {
        "api_backend": True,
        "listing_count": len(listings),
        "published_count": sum(item.get("status") == "published" for item in listings),
        "pending_listing_count": sum(
            item.get("status") == "pending_review" for item in listings
        ),
        "pending_owner_count": sum(
            item.get("status") == "pending" for item in owners
        ),
        "new_property_request_count": sum(
            item.get("status") == "new" for item in property_requests
        ),
        "new_inspection_count": sum(
            item.get("status") == "new" for item in inspections
        ),
        "recent_inspections": sorted(
            inspections,
            key=lambda item: item.get("created_at", ""),
            reverse=True,
        )[:8],
    }
    return render(request, "rentals/dashboard.html", context)


@never_cache
@_staff_required
def staff_records(request):
    listings = rows("rental_listings")
    property_requests = rows("rental_property_listing_requests")
    inspections = rows("rental_inspection_requests")
    owners = rows("rental_api_owner_profiles")
    now_utc = timezone.now()
    now = timezone.localtime(now_utc)
    today_start = now.replace(hour=0, minute=0, second=0, microsecond=0)
    try:
        traffic = listing_traffic(
            today_start=today_start.isoformat(),
            seven_day_start=(now_utc - timedelta(days=7)).isoformat(),
            thirty_day_start=(now_utc - timedelta(days=30)).isoformat(),
        )
    except (APIError, HTTPError):
        logger.exception("Could not load rental listing traffic.")
        traffic = None
        messages.error(
            request,
            (
                "Traffic analytics are unavailable. Apply the latest rental "
                "Supabase migration to enable them."
            ),
        )
    traffic_by_listing = {
        str(item["listing_id"]): item
        for item in (traffic or [])
    }
    traffic_totals = {
        category: {
            "views_all_time": 0,
            "visitors_all_time": 0,
            "views_today": 0,
            "visitors_today": 0,
            "views_seven_days": 0,
            "visitors_seven_days": 0,
            "views_thirty_days": 0,
            "visitors_thirty_days": 0,
        }
        for category in (RentalListing.Category.HOME, RentalListing.Category.LAND)
    }
    listings_by_id = {item["id"]: item for item in listings}
    for listing in listings:
        listing["pk"] = listing["id"]
        listing["status_display"] = LISTING_STATUS_LABELS.get(
            listing.get("status"), listing.get("status", "")
        )
        listing_traffic_data = traffic_by_listing.get(str(listing["id"]), {})
        listing["traffic_periods"] = [
            {
                "label": "All time",
                "views": listing_traffic_data.get("views_all_time", 0),
                "visitors": listing_traffic_data.get("visitors_all_time", 0),
            },
            {
                "label": "Today",
                "views": listing_traffic_data.get("views_today", 0),
                "visitors": listing_traffic_data.get("visitors_today", 0),
            },
            {
                "label": "Last 7 days",
                "views": listing_traffic_data.get("views_seven_days", 0),
                "visitors": listing_traffic_data.get("visitors_seven_days", 0),
            },
            {
                "label": "Last 30 days",
                "views": listing_traffic_data.get("views_thirty_days", 0),
                "visitors": listing_traffic_data.get("visitors_thirty_days", 0),
            },
        ]
        category_totals = traffic_totals.get(listing.get("category"))
        if category_totals is not None:
            for key in category_totals:
                category_totals[key] += listing_traffic_data.get(key, 0)
    for profile in owners:
        profile["status_display"] = OWNER_STATUS_LABELS.get(
            profile.get("status"), profile.get("status", "")
        )
    for inspection in inspections:
        inspection["listing"] = listings_by_id.get(inspection.get("listing_id"), {})
        inspection["status_display"] = INSPECTION_STATUS_LABELS.get(
            inspection.get("status"), inspection.get("status", "")
        )
        refund_status = inspection.get(
            "refund_status", InspectionRequest.RefundStatus.NOT_REQUESTED
        )
        inspection["refund_status_display"] = REFUND_STATUS_LABELS.get(
            refund_status, refund_status
        )
    for item in property_requests:
        item["status_display"] = PROPERTY_REQUEST_STATUS_LABELS.get(
            item.get("status"), item.get("status", "")
        )
    return render(
        request,
        "rentals/staff_records.html",
        {
            "listings": listings,
            "property_requests": property_requests,
            "inspections": inspections,
            "owners": owners,
            "traffic_available": traffic is not None,
            "traffic_totals": traffic_totals,
            "listing_statuses": RentalListing.PublicationStatus.choices,
            "inspection_statuses": tuple(INSPECTION_STATUS_LABELS.items()),
            "refund_statuses": tuple(REFUND_STATUS_LABELS.items()),
            "owner_statuses": OwnerProfile.AccountStatus.choices,
            "property_request_statuses": tuple(
                PROPERTY_REQUEST_STATUS_LABELS.items()
            ),
        },
    )


@never_cache
@_staff_required
def staff_listing_create(request):
    return _staff_listing_form(request)


@never_cache
@_staff_required
def staff_listing_edit(request, pk):
    listing = row_by_id("rental_listings", pk)
    if not listing:
        raise Http404
    return _staff_listing_form(request, listing)


@require_POST
@_staff_required
def staff_listing_delete(request, pk):
    try:
        listing = row_by_id("rental_listings", pk)
        if not listing:
            raise Http404
        inspections = rows(
            "rental_inspection_requests",
            limit=1,
            listing_id=pk,
        )
        if inspections:
            messages.error(
                request,
                (
                    "This listing has viewing requests and cannot be deleted. "
                    "Archive it from the edit page to remove it from public listings "
                    "while keeping its history."
                ),
            )
            return redirect("staff_records")
        deleted_listing = delete_row("rental_listings", pk)
    except APIError:
        logger.exception("Could not delete rental listing %s.", pk)
        messages.error(request, "The listing could not be deleted. Please try again.")
        return redirect("staff_records")

    if not deleted_listing:
        raise Http404
    messages.success(request, "The listing was deleted.")
    return redirect("staff_records")


@never_cache
@require_POST
@_staff_required
def staff_listing_video_upload(request, pk):
    listing = row_by_id("rental_listings", pk)
    if not listing:
        raise Http404
    try:
        payload = json.loads(request.body)
    except (json.JSONDecodeError, UnicodeDecodeError):
        return JsonResponse({"error": "Send video details as JSON."}, status=400)
    if not isinstance(payload, dict):
        return JsonResponse({"error": "Send video details as JSON."}, status=400)

    filename = Path(str(payload.get("filename", "")).replace("\\", "/")).name
    extension = Path(filename).suffix.lower()
    video_types = {
        ".m4v": "video/x-m4v",
        ".mov": "video/quicktime",
        ".mp4": "video/mp4",
        ".webm": "video/webm",
    }
    content_type = video_types.get(extension)
    try:
        size = int(payload.get("size", 0))
    except (TypeError, ValueError):
        size = 0
    if not content_type or payload.get("content_type") != content_type:
        return JsonResponse(
            {"error": "Choose an MP4, MOV, M4V, or WEBM video."},
            status=400,
        )
    if size <= 0 or size > MAX_LISTING_VIDEO_SIZE_BYTES:
        return JsonResponse(
            {"error": "Video must be between 1 byte and 100 MB."},
            status=400,
        )

    path = f"{pk}/{uuid4().hex}{extension}"
    try:
        signed_upload = admin_client().storage.from_(
            settings.SUPABASE_VIDEO_STORAGE_BUCKET
        ).create_signed_upload_url(path)
    except (APIError, HTTPError, StorageException):
        logger.exception("Could not prepare listing video upload for %s.", pk)
        return JsonResponse(
            {"error": "Could not prepare the video upload. Please try again."},
            status=502,
        )
    storage_host = urlsplit(settings.SUPABASE_URL).hostname or ""
    if storage_host.endswith(".supabase.co"):
        project_ref = storage_host.removesuffix(".supabase.co")
        resumable_endpoint = (
            f"https://{project_ref}.storage.supabase.co"
            "/storage/v1/upload/resumable/sign"
        )
    else:
        resumable_endpoint = (
            f"{settings.SUPABASE_URL.rstrip('/')}"
            "/storage/v1/upload/resumable/sign"
        )
    token = signed_upload.get("token") if isinstance(signed_upload, dict) else None
    if not token:
        logger.error("Supabase returned no signed-upload token for listing %s.", pk)
        return JsonResponse(
            {"error": "Could not prepare the video upload. Please try again."},
            status=502,
        )
    return JsonResponse(
        {
            "path": path,
            "token": token,
            "resumable_endpoint": resumable_endpoint,
        }
    )


def _staff_listing_form(request, listing=None):
    initial = {
        key: listing.get(key)
        for key in (
            "title",
            "description",
            "address",
            "city",
            "state",
            "property_type",
            "transaction_type",
            "annual_rent",
            "sale_price",
            "bedrooms",
            "bathrooms",
            "landlord_whatsapp",
            "category",
            "status",
        )
    } if listing else {
        "category": RentalListing.Category.HOME,
        "transaction_type": RentalListing.TransactionType.RENT,
        "status": RentalListing.PublicationStatus.DRAFT,
    }
    wants_json = "application/json" in request.headers.get("Accept", "")
    form_data = request.POST.copy() if request.method == "POST" else None
    if wants_json and form_data is not None and not listing:
        form_data["status"] = RentalListing.PublicationStatus.DRAFT
    form = StaffRentalListingForm(
        form_data,
        request.FILES or None,
        initial=initial,
    )

    def form_response():
        if wants_json:
            return JsonResponse(
                {
                    "error": (
                        form.errors.as_text()
                        or "The listing could not be saved. Please try again."
                    )
                },
                status=400,
            )
        return render(
            request,
            "rentals/staff_listing_form.html",
            {"form": form, "listing": listing},
        )

    if request.method == "POST" and form.is_valid():
        data = form.cleaned_data
        action = request.POST.get("action")
        if action != "save":
            form.add_error(None, "Choose save to update the listing.")
        else:
            photos = data.get("photos") or []
            try:
                existing_photos = (
                    rows("rental_listing_photos", listing_id=listing["id"])
                    if listing and photos
                    else []
                )
            except APIError:
                logger.exception("Could not check staff rental listing photos.")
                form.add_error(
                    None,
                    "The listing photos could not be checked. Please try again.",
                )
                return form_response()
            if len(existing_photos) + len(photos) > MAX_LISTING_PHOTOS:
                form.add_error(
                    "photos",
                    f"A listing can have no more than {MAX_LISTING_PHOTOS} photos total.",
                )
                return form_response()
            values = {
                key: data[key]
                for key in (
                    "title",
                    "description",
                    "address",
                    "city",
                    "state",
                    "property_type",
                    "transaction_type",
                    "annual_rent",
                    "sale_price",
                    "bedrooms",
                    "bathrooms",
                    "landlord_whatsapp",
                    "category",
                    "status",
                )
            }
            values.update(
                {
                    "owner_auth_id": listing.get("owner_auth_id") if listing else None,
                    "updated_at": timezone.now().isoformat(),
                }
            )
            video_path = data.get("video_path", "").strip()
            if video_path:
                expected_path = (
                    re.fullmatch(
                        rf"{re.escape(str(listing['id']))}/"
                        r"[a-f0-9]{32}\.(?:m4v|mov|mp4|webm)",
                        video_path,
                    )
                    if listing
                    else None
                )
                try:
                    duration = float(data.get("video_duration", ""))
                except (TypeError, ValueError):
                    duration = float("nan")
                if (
                    not expected_path
                    or not math.isfinite(duration)
                    or duration <= 0
                    or duration > MAX_LISTING_VIDEO_DURATION_SECONDS
                ):
                    form.add_error(
                        "video",
                        "The uploaded video must be no longer than 3 minutes.",
                    )
                    return form_response()
                try:
                    storage = admin_client().storage.from_(
                        settings.SUPABASE_VIDEO_STORAGE_BUCKET
                    )
                    video_info = storage.info(video_path)
                    metadata = video_info.get("metadata") or {}
                    stored_size = int(
                        metadata.get(
                            "size",
                            metadata.get(
                                "contentLength",
                                video_info.get(
                                    "size",
                                    video_info.get("contentLength", 0),
                                ),
                            ),
                        )
                    )
                    stored_type = (
                        metadata.get("mimetype")
                        or metadata.get("contentType")
                        or metadata.get("content_type")
                        or video_info.get("mimetype")
                        or video_info.get("contentType")
                        or video_info.get("content_type")
                        or ""
                    )
                    expected_type = {
                        ".m4v": "video/x-m4v",
                        ".mov": "video/quicktime",
                        ".mp4": "video/mp4",
                        ".webm": "video/webm",
                    }[Path(video_path).suffix.lower()]
                    if stored_size <= 0 or stored_size > MAX_LISTING_VIDEO_SIZE_BYTES:
                        raise ValueError(
                            "The uploaded video must be 100 MB or smaller."
                        )
                    if (
                        stored_type
                        and stored_type.split(";", 1)[0].strip().lower()
                        not in {expected_type, "application/octet-stream"}
                    ):
                        raise ValueError(
                            "The uploaded video has an invalid file type."
                        )
                    values["video_url"] = storage.get_public_url(video_path)
                except (
                    StorageException,
                    APIError,
                    HTTPError,
                    ValueError,
                    TypeError,
                ):
                    logger.exception(
                        "Could not verify uploaded video for listing %s.",
                        listing["id"] if listing else "new listing",
                    )
                    form.add_error(
                        "video",
                        "The uploaded video could not be verified. Please retry.",
                    )
                    return form_response()
            try:
                if listing:
                    saved_listing = update(
                        "rental_listings",
                        listing["id"],
                        values,
                    )
                else:
                    slug_base = slugify(data["title"]) or "rental"
                    values["slug"] = f"{slug_base}-{uuid4().hex[:8]}"
                    saved_listing = insert("rental_listings", values)
                if not saved_listing:
                    form.add_error(
                        None,
                        "The listing could not be saved. Please try again.",
                    )
                    return form_response()
                if photos:
                    next_position = len(existing_photos)
                    for offset, photo in enumerate(photos):
                        photo_data = upload_listing_photo(
                            photo,
                            saved_listing["id"],
                            next_position + offset,
                        )
                        insert("rental_listing_photos", photo_data)
                if wants_json:
                    return JsonResponse(
                        {
                            "listing_id": saved_listing["id"],
                            "edit_url": reverse(
                                "staff_listing_edit",
                                args=(saved_listing["id"],),
                            ),
                            "upload_url": reverse(
                                "staff_listing_video_upload",
                                args=(saved_listing["id"],),
                            ),
                        }
                    )
                video = data.get("video")
                if video:
                    video_url = upload_listing_video(video, saved_listing["id"])
                    updated_listing = update(
                        "rental_listings",
                        saved_listing["id"],
                        {"video_url": video_url},
                    )
                    if not updated_listing:
                        form.add_error(
                            "video",
                            "The video was uploaded, but its listing could not be updated. Please retry.",
                        )
                        return form_response()
            except (APIError, StorageException):
                logger.exception("Could not save staff rental listing.")
                form.add_error(
                    None,
                    "The listing or its photos could not be saved completely. Review the listing before retrying.",
                )
            else:
                messages.success(request, "The listing was saved.")
                return redirect("staff_records")
    return form_response()


@require_POST
@_staff_required
def staff_update_record(request, record_type, record_id):
    status = request.POST.get("status", "")
    notes = request.POST.get("staff_notes", "").strip()
    refund_status = request.POST.get("refund_status")
    tables = {
        "listing": ("rental_listings", dict(RentalListing.PublicationStatus.choices)),
        "inspection": ("rental_inspection_requests", INSPECTION_STATUS_LABELS),
        "property-request": (
            "rental_property_listing_requests",
            PROPERTY_REQUEST_STATUS_LABELS,
        ),
        "owner": ("rental_api_owner_profiles", OWNER_STATUS_LABELS),
    }
    if record_type not in tables:
        raise Http404
    table, allowed_statuses = tables[record_type]
    if status not in allowed_statuses:
        raise Http404
    if (
        record_type == "listing"
        and status == RentalListing.PublicationStatus.PUBLISHED
    ):
        try:
            listing = row_by_id("rental_listings", record_id)
        except APIError:
            logger.exception(
                "Could not verify landlord WhatsApp for rental listing %s.",
                record_id,
            )
            messages.error(
                request,
                (
                    "The listing could not be checked before publishing. "
                    "Please try again."
                ),
            )
            return redirect("staff_records")
        if not listing:
            raise Http404
        if not (listing.get("landlord_whatsapp") or "").strip():
            messages.error(
                request,
                "Add the landlord WhatsApp number before publishing this listing.",
            )
            return redirect("staff_records")
    values = {"status": status}
    if record_type in {"inspection", "property-request"}:
        values["staff_notes"] = notes
    if record_type == "inspection" and refund_status is not None:
        if refund_status not in REFUND_STATUS_LABELS:
            raise Http404
        try:
            inspection = row_by_id("rental_inspection_requests", record_id)
            if not inspection:
                raise Http404
            current_refund_status = inspection.get(
                "refund_status", InspectionRequest.RefundStatus.NOT_REQUESTED
            )
            allowed_transitions = {
                InspectionRequest.RefundStatus.NOT_REQUESTED: {
                    InspectionRequest.RefundStatus.NOT_REQUESTED,
                    InspectionRequest.RefundStatus.PENDING_REVIEW,
                    InspectionRequest.RefundStatus.ELIGIBLE,
                },
                InspectionRequest.RefundStatus.PENDING_REVIEW: {
                    InspectionRequest.RefundStatus.PENDING_REVIEW,
                    InspectionRequest.RefundStatus.ELIGIBLE,
                    InspectionRequest.RefundStatus.REJECTED,
                },
                InspectionRequest.RefundStatus.ELIGIBLE: {
                    InspectionRequest.RefundStatus.ELIGIBLE,
                    InspectionRequest.RefundStatus.REFUNDED,
                    InspectionRequest.RefundStatus.REJECTED,
                },
            }
            if refund_status not in allowed_transitions.get(
                current_refund_status, set()
            ):
                messages.error(
                    request,
                    "This refund status cannot be changed from its current state.",
                )
                return redirect("staff_records")
            refund_notes = request.POST.get("refund_notes", "").strip()
            if refund_status != current_refund_status and not refund_notes:
                messages.error(request, "Add a note explaining this refund decision.")
                return redirect("staff_records")
            if (
                refund_status != current_refund_status
                and refund_status
                in {
                    InspectionRequest.RefundStatus.ELIGIBLE,
                    InspectionRequest.RefundStatus.REFUNDED,
                }
            ):
                listing = row_by_id("rental_listings", inspection.get("listing_id"))
                if (
                    not listing
                    or listing.get("status") != RentalListing.PublicationStatus.PUBLISHED
                ):
                    messages.error(
                        request,
                        (
                            "A refund is only available when NaijaRooms confirms "
                            "the property is unavailable while it remains listed."
                        ),
                    )
                    return redirect("staff_records")
                if (
                    not inspection.get("payment_reference")
                    or inspection.get("payment_amount_kobo")
                    not in VALID_INSPECTION_PAYMENT_AMOUNTS_KOBO
                    or inspection.get("payment_currency") != "NGN"
                ):
                    messages.error(
                        request,
                        "This request has no verified inspection payment to refund.",
                    )
                    return redirect("staff_records")
            values["refund_status"] = refund_status
            values["refund_notes"] = refund_notes
            if (
                refund_status == InspectionRequest.RefundStatus.REFUNDED
                and refund_status != current_refund_status
            ):
                if current_refund_status != InspectionRequest.RefundStatus.ELIGIBLE:
                    messages.error(
                        request,
                        "Confirm refund eligibility before recording a refund.",
                    )
                    return redirect("staff_records")
                refund_reference = request.POST.get("refund_reference", "").strip()
                if not refund_reference:
                    messages.error(
                        request,
                        "Enter the Paystack refund reference after processing the refund.",
                    )
                    return redirect("staff_records")
                values["refund_reference"] = refund_reference
        except APIError:
            logger.exception(
                "Could not verify refund eligibility for inspection request %s.",
                record_id,
            )
            messages.error(
                request,
                "Refund eligibility could not be verified. Please try again.",
            )
            return redirect("staff_records")
    try:
        if record_type == "owner":
            result = (
                admin_client()
                .table(table)
                .update(values)
                .eq("user_id", record_id)
                .select("user_id")
                .execute()
                .data
            )
        else:
            result = update(table, record_id, values)
    except APIError:
        logger.exception("Could not update rental %s record %s.", record_type, record_id)
        messages.error(request, "The record could not be updated. Please try again.")
    else:
        if not result:
            raise Http404
        messages.success(request, "The record was updated.")
    return redirect("staff_records")


def owner_dashboard(request, profile):
    listings = owner_listings(profile["user_id"])
    for listing in listings:
        listing["pk"] = listing["id"]
        listing["status_display"] = LISTING_STATUS_LABELS.get(
            listing.get("status"), listing.get("status", "")
        )
        listing["transaction_type_display"] = dict(
            RentalListing.TransactionType.choices
        ).get(listing.get("transaction_type"), listing.get("transaction_type", ""))
    template = (
        "rentals/home_owner_dashboard.html"
        if profile["owner_type"] == OwnerProfile.OwnerType.HOME
        else "rentals/land_owner_dashboard.html"
    )
    return render(
        request,
        template,
        {
            "profile": profile,
            "owner_name": " ".join(
                filter(None, (profile.get("first_name"), profile.get("last_name")))
            ) or profile.get("username", profile.get("email", "")),
            "listings": listings,
            "listing_count": len(listings),
            "published_count": sum(
                item.get("status") == "published" for item in listings
            ),
            "pending_count": sum(
                item.get("status") == "pending_review" for item in listings
            ),
        },
    )


@never_cache
@_owner_required
def home_owner_dashboard(request):
    if request.rental_owner_profile["owner_type"] != OwnerProfile.OwnerType.HOME:
        raise Http404
    return owner_dashboard(request, request.rental_owner_profile)


@never_cache
@_owner_required
def land_owner_dashboard(request):
    if request.rental_owner_profile["owner_type"] != OwnerProfile.OwnerType.LAND:
        raise Http404
    return owner_dashboard(request, request.rental_owner_profile)


@never_cache
@_owner_required
def owner_listing_create(request):
    return _owner_listing_form(request)


@never_cache
@_owner_required
def owner_listing_edit(request, pk):
    listing = row_by_id("rental_listings", pk)
    profile = request.rental_owner_profile
    if (
        not listing
        or listing.get("owner_auth_id") != profile["user_id"]
        or listing.get("status")
        in {
            RentalListing.PublicationStatus.PUBLISHED,
            RentalListing.PublicationStatus.RENTED,
            RentalListing.PublicationStatus.ARCHIVED,
        }
    ):
        raise Http404
    return _owner_listing_form(request, listing)


def _owner_listing_form(request, listing=None):
    profile = request.rental_owner_profile
    initial = {
        key: listing.get(key)
        for key in (
            "title",
            "description",
            "address",
            "city",
            "state",
            "property_type",
            "transaction_type",
            "annual_rent",
            "sale_price",
            "bedrooms",
            "bathrooms",
        )
    } if listing else None
    form = OwnerListingForm(request.POST or None, request.FILES or None, initial=initial)
    if profile["owner_type"] == OwnerProfile.OwnerType.HOME:
        form.fields["transaction_type"].choices = (
            (RentalListing.TransactionType.RENT, "For rent"),
        )
    if request.method == "POST" and form.is_valid():
        data = form.cleaned_data
        action = request.POST.get("action")
        if action not in {"draft", "submit"}:
            form.add_error(None, "Choose whether to save a draft or submit for review.")
        else:
            photos = form.cleaned_data.get("photos") or []
            try:
                existing_photos = (
                    rows("rental_listing_photos", listing_id=listing["id"])
                    if listing and photos
                    else []
                )
            except APIError:
                logger.exception("Could not check owner rental listing photos.")
                form.add_error(
                    None,
                    "Your listing photos could not be checked. Please try again.",
                )
                return render(
                    request,
                    "rentals/owner_listing_form.html",
                    {"form": form, "listing": listing, "profile": profile},
                )
            if len(existing_photos) + len(photos) > MAX_LISTING_PHOTOS:
                form.add_error(
                    "photos",
                    f"A listing can have no more than {MAX_LISTING_PHOTOS} photos total.",
                )
                return render(
                    request,
                    "rentals/owner_listing_form.html",
                    {"form": form, "listing": listing, "profile": profile},
                )
            values = {
                key: data[key]
                for key in (
                    "title",
                    "description",
                    "address",
                    "city",
                    "state",
                    "property_type",
                    "transaction_type",
                    "annual_rent",
                    "sale_price",
                    "bedrooms",
                    "bathrooms",
                )
            }
            values.update(
                {
                    "owner_auth_id": profile["user_id"],
                    "category": (
                        RentalListing.Category.HOME
                        if profile["owner_type"] == OwnerProfile.OwnerType.HOME
                        else RentalListing.Category.LAND
                    ),
                    "status": (
                        RentalListing.PublicationStatus.PENDING_REVIEW
                        if action == "submit"
                        else RentalListing.PublicationStatus.DRAFT
                    ),
                    "updated_at": timezone.now().isoformat(),
                }
            )
            try:
                if listing:
                    saved_listing = update("rental_listings", listing["id"], values)
                else:
                    slug_base = slugify(data["title"]) or "rental"
                    values["slug"] = f"{slug_base}-{uuid4().hex[:8]}"
                    saved_listing = insert("rental_listings", values)
                if not saved_listing:
                    form.add_error(
                        None,
                        "Your listing could not be saved. Please try again.",
                    )
                    return render(
                        request,
                        "rentals/owner_listing_form.html",
                        {"form": form, "listing": listing, "profile": profile},
                    )
                if photos:
                    next_position = len(existing_photos)
                    for offset, photo in enumerate(photos):
                        photo_data = upload_listing_photo(
                            photo,
                            saved_listing["id"],
                            next_position + offset,
                        )
                        insert("rental_listing_photos", photo_data)
            except (APIError, StorageException):
                logger.exception("Could not save owner rental listing.")
                form.add_error(
                    None,
                    "Your listing could not be saved completely. Please contact NaijaRooms before retrying.",
                )
                return render(
                    request,
                    "rentals/owner_listing_form.html",
                    {"form": form, "listing": listing, "profile": profile},
                )
            messages.success(
                request,
                "Your listing was submitted for review."
                if action == "submit"
                else "Your listing draft was saved.",
            )
            return redirect(
                "home_owner_dashboard"
                if profile["owner_type"] == OwnerProfile.OwnerType.HOME
                else "land_owner_dashboard"
            )
    return render(
        request,
        "rentals/owner_listing_form.html",
        {"form": form, "listing": listing, "profile": profile},
    )
