from functools import lru_cache
from urllib.parse import urlsplit
from uuid import uuid4

from django.conf import settings
from django.core.exceptions import ImproperlyConfigured

from supabase import create_client

from .models import RentalListing
from .upload_limits import MAX_LISTING_PHOTOS


@lru_cache(maxsize=1)
def admin_client():
    if not settings.SUPABASE_URL or not settings.SUPABASE_SERVICE_ROLE_KEY:
        raise ImproperlyConfigured(
            "Configure SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY."
        )
    return create_client(
        settings.SUPABASE_URL,
        settings.SUPABASE_SERVICE_ROLE_KEY,
    )


def auth_client():
    if not settings.SUPABASE_URL or not settings.SUPABASE_ANON_KEY:
        raise ImproperlyConfigured(
            "Configure SUPABASE_URL and SUPABASE_ANON_KEY."
        )
    return create_client(settings.SUPABASE_URL, settings.SUPABASE_ANON_KEY)


def rows(table, *, limit=1000, **filters):
    query = admin_client().table(table).select("*").limit(limit)
    for column, value in filters.items():
        query = query.eq(column, value)
    return query.execute().data or []


def row_by_id(table, row_id):
    result = rows(table, id=row_id)
    return result[0] if result else None


def insert(table, values):
    result = (
        admin_client()
        .table(table)
        .insert(values)
        .select("*")
        .execute()
        .data
    )
    return result[0] if result else None


def update(table, row_id, values):
    result = (
        admin_client()
        .table(table)
        .update(values)
        .eq("id", row_id)
        .select("*")
        .execute()
        .data
    )
    return result[0] if result else None


def delete_row(table, row_id):
    result = (
        admin_client()
        .table(table)
        .delete()
        .eq("id", row_id)
        .select("id")
        .execute()
        .data
    )
    return result[0] if result else None


def record_listing_view(listing_id, visitor_hash):
    admin_client().rpc(
        "record_rental_listing_view",
        {
            "p_listing_id": listing_id,
            "p_visitor_hash": visitor_hash,
        },
    ).execute()


def listing_traffic(*, today_start, seven_day_start, thirty_day_start):
    result = admin_client().rpc(
        "get_rental_listing_traffic",
        {
            "p_today_start": today_start,
            "p_seven_day_start": seven_day_start,
            "p_thirty_day_start": thirty_day_start,
        },
    ).execute()
    return result.data or []


def owner_profile(owner_id):
    result = rows("rental_api_owner_profiles", user_id=owner_id, limit=1)
    return result[0] if result else None


def owner_listings(owner_id):
    return rows("rental_listings", owner_auth_id=owner_id, limit=500)


def public_listings(
    category=RentalListing.Category.HOME,
    transaction_type=RentalListing.TransactionType.RENT,
):
    client = admin_client()

    def published_query(listing_category, listing_transaction_type):
        query = (
            client.table("rental_listings")
            .select("*")
            .eq("status", RentalListing.PublicationStatus.PUBLISHED)
            .eq("category", listing_category)
        )
        if listing_transaction_type:
            query = query.eq("transaction_type", listing_transaction_type)
        return query.order("updated_at", desc=True).limit(500).execute().data or []

    result = published_query(category, transaction_type)
    if category == RentalListing.Category.LAND and transaction_type in {
        None,
        RentalListing.TransactionType.SALE,
    }:
        home_sales = published_query(
            RentalListing.Category.HOME,
            RentalListing.TransactionType.SALE,
        )
        result.extend(home_sales)
        result.sort(
            key=lambda listing: listing.get("updated_at", ""),
            reverse=True,
        )

    listing_ids = [listing["id"] for listing in result]
    photos_by_listing = {}
    if listing_ids:
        photos = (
            client
            .table("rental_listing_photos")
            .select("*")
            .in_("listing_id", listing_ids)
            .order("position")
            .execute()
            .data
        ) or []
        for photo in photos:
            image_url = photo.get("image") or ""
            if urlsplit(image_url).scheme == "https":
                listing_photos = photos_by_listing.setdefault(
                    photo["listing_id"],
                    [],
                )
                if len(listing_photos) < MAX_LISTING_PHOTOS:
                    listing_photos.append(photo)
    for listing in result:
        listing["photos"] = photos_by_listing.get(listing["id"], [])
        listing["primary_photo"] = (
            listing["photos"][0] if listing["photos"] else None
        )
        annual_rent = listing.get("annual_rent") or 0
        listing["monthly_rent"] = (annual_rent + 11) // 12
    return result


def owner_names_for_listings(owner_ids):
    user_ids = sorted({str(owner_id) for owner_id in owner_ids if owner_id})
    if not user_ids:
        return {}
    profiles = (
        admin_client()
        .table("rental_api_owner_profiles")
        .select("user_id,first_name,last_name")
        .in_("user_id", user_ids)
        .execute()
        .data
        or []
    )
    return {
        str(profile["user_id"]): " ".join(
            name
            for name in (
                str(profile.get("first_name") or "").strip(),
                str(profile.get("last_name") or "").strip(),
            )
            if name
        )
        for profile in profiles
        if profile.get("user_id")
    }


def listing_by_slug(slug, *, published_only=False):
    query = admin_client().table("rental_listings").select("*").eq("slug", slug)
    if published_only:
        query = query.eq("status", "published")
    results = query.limit(1).execute().data or []
    return results[0] if results else None


def upload_listing_photo(file, listing_id, position):
    bucket = settings.SUPABASE_STORAGE_BUCKET
    suffix = {
        "JPEG": ".jpg",
        "PNG": ".png",
        "WEBP": ".webp",
    }[file.image_format]
    path = f"rental-listings/{listing_id}/{position}-{uuid4().hex}{suffix}"
    storage = admin_client().storage.from_(bucket)
    storage.upload(
        path,
        file.read(),
        {
            "content-type": f"image/{file.image_format.lower()}",
            "upsert": "true",
        },
    )
    return {
        "listing_id": listing_id,
        "image": storage.get_public_url(path),
        "caption": "",
        "position": position,
    }


def upload_listing_video(file, listing_id):
    extension = file.name.rsplit(".", 1)[-1].lower()
    path = f"rental-listings/{listing_id}/{uuid4().hex}.{extension}"
    storage = admin_client().storage.from_(settings.SUPABASE_VIDEO_STORAGE_BUCKET)
    storage.upload(
        path,
        file.read(),
        {
            "content-type": file.video_mime_type,
            "upsert": "true",
        },
    )
    return storage.get_public_url(path)
