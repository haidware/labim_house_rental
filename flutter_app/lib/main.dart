import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import 'services/video_fullscreen.dart';
import 'whatsapp_window_stub.dart'
    if (dart.library.js_interop) 'whatsapp_window_web.dart'
    as whatsapp_window;
import 'payment_callback_stub.dart'
    if (dart.library.js_interop) 'payment_callback_web.dart'
    as payment_callback;
import 'paystack_window_stub.dart'
    if (dart.library.js_interop) 'paystack_window_web.dart'
    as paystack_window;

const _navy = Color(0xFF153D4C);
const _teal = Color(0xFF17607A);
const _muted = Color(0xFF64777B);
const _line = Color(0xFFDFE8E9);
const _pale = Color(0xFFF0F6F6);
const _gold = Color(0xFFFFC629);
const _mainAppUrl = 'https://naijarooms.com';
final _naira = NumberFormat.currency(
  locale: 'en_NG',
  symbol: '₦',
  decimalDigits: 0,
);

String get _rentalProxyPrefix =>
    Uri.base.path == '/rentals' || Uri.base.path.startsWith('/rentals/')
    ? '/rentals'
    : '';

Uri rentalListingShareUri({
  required Uri baseUri,
  required bool landProperties,
  required String slug,
  String proxyPrefix = '',
}) => Uri(
  scheme: baseUri.scheme,
  host: baseUri.host,
  port: baseUri.hasPort ? baseUri.port : null,
  path: '$proxyPrefix/${landProperties ? 'land' : 'homes'}/$slug/',
);

void main() {
  final query = Uri.base.queryParameters;
  final callbackReference = query['reference'] ?? query['trxref'];
  final callbackListingSlug = query['inspection_listing'];
  final isInspectionPaymentCallback =
      query['inspection_payment'] == '1' &&
      callbackReference != null &&
      RegExp(r'^NRINS-[a-f0-9]{32}$').hasMatch(callbackReference) &&
      callbackListingSlug != null &&
      callbackListingSlug.isNotEmpty;
  final callbackCategory = query['inspection_category'];
  if (query.containsKey('inspection_payment')) {
    final cleanQuery = Map<String, String>.from(query)
      ..remove('inspection_payment')
      ..remove('inspection_listing')
      ..remove('inspection_category')
      ..remove('reference')
      ..remove('trxref');
    payment_callback.cleanCallbackUrl(
      Uri.base.replace(queryParameters: cleanQuery).toString(),
    );
  }

  final pathSegments = Uri.base.pathSegments
      .where((segment) => segment.isNotEmpty)
      .toList();
  final isRentalProxy =
      pathSegments.isNotEmpty && pathSegments.first == 'rentals';
  final appPathSegments = isRentalProxy
      ? pathSegments.skip(1).toList()
      : pathSegments;
  final path = appPathSegments.isNotEmpty ? appPathSegments.first : '';
  final initialListingSlug = isInspectionPaymentCallback
      ? callbackListingSlug
      : appPathSegments.length > 1 && (path == 'land' || path == 'homes')
      ? appPathSegments[1]
      : null;
  runApp(
    RoomsRentalApp(
      landProperties: isInspectionPaymentCallback
          ? callbackCategory == 'land'
          : path == 'land',
      initialListingSlug: initialListingSlug,
      initialPaymentReference: isInspectionPaymentCallback
          ? callbackReference
          : null,
    ),
  );
}

class RoomsRentalApp extends StatelessWidget {
  const RoomsRentalApp({
    super.key,
    this.landProperties = false,
    this.initialListingSlug,
    this.initialPaymentReference,
  });

  final bool landProperties;
  final String? initialListingSlug;
  final String? initialPaymentReference;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: landProperties
          ? 'NaijaRooms | Land and properties'
          : 'NaijaRooms | Homes for rent',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: _teal),
        scaffoldBackgroundColor: const Color(0xFFF8FAFB),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: Colors.white,
          labelStyle: const TextStyle(color: _muted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: _line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(14),
            borderSide: const BorderSide(color: _line),
          ),
        ),
      ),
      home: RentalHomePage(
        landProperties: landProperties,
        initialListingSlug: initialListingSlug,
        initialPaymentReference: initialPaymentReference,
      ),
    );
  }
}

class RentalListing {
  const RentalListing({
    required this.slug,
    required this.title,
    required this.ownerName,
    required this.description,
    required this.address,
    required this.city,
    required this.state,
    required this.propertyType,
    required this.bedrooms,
    required this.bathrooms,
    required this.annualRent,
    required this.monthlyRent,
    required this.transactionType,
    required this.salePrice,
    required this.photos,
    required this.videoUrl,
  });

  factory RentalListing.fromJson(Map<String, dynamic> json) => RentalListing(
    slug: json['slug']?.toString() ?? '',
    title: json['title']?.toString() ?? '',
    ownerName: json['owner_name']?.toString().trim() ?? '',
    description: json['description']?.toString() ?? '',
    address: json['address']?.toString() ?? '',
    city: json['city']?.toString() ?? '',
    state: json['state']?.toString() ?? '',
    propertyType: json['property_type']?.toString() ?? '',
    bedrooms: (json['bedrooms'] as num?)?.toInt() ?? 0,
    bathrooms: (json['bathrooms'] as num?)?.toInt() ?? 0,
    annualRent: (json['annual_rent'] as num?)?.toInt() ?? 0,
    monthlyRent: (json['monthly_rent'] as num?)?.toInt() ?? 0,
    transactionType: json['transaction_type']?.toString() ?? 'rent',
    salePrice: (json['sale_price'] as num?)?.toInt() ?? 0,
    photos: (json['photos'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map((photo) => RentalPhoto.fromJson(photo))
        .toList(),
    videoUrl: json['video_url']?.toString() ?? '',
  );

  final String slug;
  final String title;
  final String ownerName;
  final String description;
  final String address;
  final String city;
  final String state;
  final String propertyType;
  final int bedrooms;
  final int bathrooms;
  final int annualRent;
  final int monthlyRent;
  final String transactionType;
  final int salePrice;
  final List<RentalPhoto> photos;
  final String videoUrl;

  String get priceLabel => transactionType == 'sale'
      ? '${_naira.format(salePrice)} asking price'
      : '${_naira.format(monthlyRent)} / approx. month';

  String get location => [
    if (address.isNotEmpty) address,
    city,
    state,
  ].where((value) => value.isNotEmpty).join(', ');
}

class RentalPhoto {
  const RentalPhoto(this.image, this.caption);

  factory RentalPhoto.fromJson(Map<String, dynamic> json) => RentalPhoto(
    json['image']?.toString() ?? '',
    json['caption']?.toString() ?? '',
  );

  final String image;
  final String caption;
}

class RentalApiException implements Exception {
  const RentalApiException(
    this.message, [
    this.errors = const {},
    this.statusCode,
  ]);

  final String message;
  final Map<String, String> errors;
  final int? statusCode;
}

class InspectionRequestSubmission {
  const InspectionRequestSubmission({
    required this.message,
    required this.whatsappNumber,
  });

  final String message;
  final String whatsappNumber;
}

class InspectionPaymentAuthorization {
  const InspectionPaymentAuthorization({
    required this.reference,
    required this.email,
  });

  final String reference;
  final String email;
}

class InspectionPaymentCheckout {
  const InspectionPaymentCheckout({
    required this.reference,
    required this.authorizationUrl,
  });

  final String reference;
  final Uri authorizationUrl;
}

class PropertyRequestSubmission {
  const PropertyRequestSubmission({
    required this.message,
    required this.whatsappUrl,
  });

  final String message;
  final Uri whatsappUrl;
}

class RentalApi {
  RentalApi({
    http.Client? client,
    Future<bool> Function(Uri)? whatsappLauncher,
    Future<bool> Function()? whatsappWindowPreparer,
    Future<bool> Function(Uri)? paystackLauncher,
    String? proxyPrefix,
  }) : _client = client ?? http.Client(),
       _whatsappLauncher = whatsappLauncher,
       _whatsappWindowPreparer = whatsappWindowPreparer,
       _paystackLauncher = paystackLauncher,
       _proxyPrefix = proxyPrefix ?? _rentalProxyPrefix;

  final http.Client _client;
  final Future<bool> Function(Uri)? _whatsappLauncher;
  final Future<bool> Function()? _whatsappWindowPreparer;
  final Future<bool> Function(Uri)? _paystackLauncher;
  whatsapp_window.WhatsAppWindow? _whatsappWindow;
  final String _proxyPrefix;
  String? _csrfToken;

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.base.resolve('$_proxyPrefix$path').replace(queryParameters: query);

  Future<Map<String, dynamic>> _decode(http.Response response) async {
    final dynamic body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      throw const RentalApiException(
        'The rental service returned an invalid response.',
      );
    }
    if (body is! Map<String, dynamic>) {
      throw const RentalApiException(
        'The rental service returned an invalid response.',
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final rawErrors = body['errors'];
      final errors = rawErrors is Map<String, dynamic>
          ? rawErrors.map(
              (key, value) => MapEntry(
                key,
                value is List ? value.join(' ') : value.toString(),
              ),
            )
          : <String, String>{};
      final message =
          body['error']?.toString() ?? 'The request could not be completed.';
      final details = errors.values
          .where((value) => value.isNotEmpty)
          .join(' ');
      throw RentalApiException(
        details.isEmpty ? message : '$message $details',
        errors,
        response.statusCode,
      );
    }
    return body;
  }

  Future<({List<RentalListing> listings, List<String> cities})> loadListings({
    String category = 'home',
    String transactionType = 'rent',
    String location = '',
    String city = '',
    String budget = '',
  }) async {
    final response = await _client.get(
      _uri('/api/public/listings/', {
        'category': category,
        'transaction_type': transactionType,
        if (location.isNotEmpty) 'location': location,
        if (city.isNotEmpty) 'city': city,
        if (budget.isNotEmpty) 'budget': budget,
      }),
    );
    final data = await _decode(response);
    _csrfToken = data['csrf_token']?.toString();
    return (
      listings: (data['listings'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(RentalListing.fromJson)
          .toList(),
      cities: (data['cities'] as List<dynamic>? ?? const [])
          .map((city) => city.toString())
          .toList(),
    );
  }

  Future<void> _ensureCsrfToken() async {
    if (_csrfToken != null) return;
    final response = await _client.get(_uri('/api/public/csrf/'));
    final data = await _decode(response);
    _csrfToken = data['csrf_token']?.toString();
  }

  Future<Map<String, dynamic>> _post(
    String path,
    Map<String, dynamic> data,
  ) async {
    await _ensureCsrfToken();
    final response = await _client.post(
      _uri(path),
      headers: {
        'Content-Type': 'application/json',
        'X-CSRFToken': _csrfToken ?? '',
      },
      body: jsonEncode(data),
    );
    return _decode(response);
  }

  Future<PropertyRequestSubmission> requestProperty({
    required String ownerName,
    required String phone,
    required String propertyType,
    required String address,
  }) async {
    final result = await _post('/api/public/property-requests/', {
      'owner_name': ownerName,
      'phone': phone,
      'property_type': propertyType,
      'address': address,
      'terms_accepted': true,
    });
    final whatsappUrl = Uri.tryParse(result['whatsapp_url']?.toString() ?? '');
    if (whatsappUrl == null ||
        whatsappUrl.scheme != 'https' ||
        whatsappUrl.host != 'wa.me') {
      throw const RentalApiException(
        'The request was saved, but the admin WhatsApp link is unavailable.',
      );
    }
    return PropertyRequestSubmission(
      message:
          result['message']?.toString() ??
          'Your request was saved. Review and send it in WhatsApp.',
      whatsappUrl: whatsappUrl,
    );
  }

  Future<InspectionPaymentCheckout> initializeInspectionPayment({
    required RentalListing listing,
    required String email,
  }) async {
    final result = await _post(
      '/api/public/listings/${Uri.encodeComponent(listing.slug)}/inspection-payments/initialize/',
      {'email': email},
    );
    final authorizationUrl = Uri.tryParse(
      result['authorization_url']?.toString() ?? '',
    );
    if (authorizationUrl == null ||
        authorizationUrl.scheme != 'https' ||
        authorizationUrl.host != 'checkout.paystack.com') {
      throw const RentalApiException(
        'Paystack returned an invalid checkout link. Please try again.',
      );
    }
    final reference = result['reference']?.toString() ?? '';
    if (!RegExp(r'^NRINS-[a-f0-9]{32}$').hasMatch(reference)) {
      throw const RentalApiException(
        'Paystack returned an invalid payment reference. Please try again.',
      );
    }
    return InspectionPaymentCheckout(
      reference: reference,
      authorizationUrl: authorizationUrl,
    );
  }

  Future<bool> launchPaystackCheckout(Uri uri) {
    final launcher = _paystackLauncher;
    if (launcher != null) return launcher(uri);
    if (kIsWeb) {
      paystack_window.navigateToPaystack(uri.toString());
      return Future.value(true);
    }
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<String?> verifyInspectionPayment({
    required RentalListing listing,
    String? email,
    required String reference,
  }) async {
    try {
      final result = await _post(
        '/api/public/listings/${Uri.encodeComponent(listing.slug)}/inspection-payments/verify/',
        {
          if (email != null && email.isNotEmpty) 'email': email,
          'reference': reference,
        },
      );
      if (result['verified'] != true || result['reference'] != reference) {
        return null;
      }
      final verifiedEmail = result['email']?.toString() ?? email ?? '';
      if (verifiedEmail.isEmpty) {
        throw const RentalApiException(
          'Paystack confirmed payment without returning the checkout email.',
        );
      }
      return verifiedEmail;
    } on RentalApiException catch (error) {
      if (error.statusCode == 402) return null;
      rethrow;
    }
  }

  Future<InspectionRequestSubmission> requestInspection({
    required RentalListing listing,
    required String paymentReference,
    required String guestName,
    required String email,
    required String phone,
    required String preferredDate,
    required String message,
  }) async {
    final result = await _post(
      '/api/public/listings/${Uri.encodeComponent(listing.slug)}/inspection-requests/',
      {
        'payment_reference': paymentReference,
        'guest_name': guestName,
        'email': email,
        'phone': phone,
        'preferred_date': preferredDate,
        'message': message,
      },
    );
    final whatsappNumber = result['whatsapp_number']?.toString().trim() ?? '';
    if (whatsappNumber.isEmpty) {
      throw const RentalApiException(
        'The landlord WhatsApp number is not configured for this listing. Please contact NaijaRooms.',
      );
    }
    return InspectionRequestSubmission(
      message:
          result['message']?.toString() ?? 'Your viewing request was saved.',
      whatsappNumber: whatsappNumber,
    );
  }

  Future<void> recordListingView(String slug) async {
    await _post(
      '/api/public/listings/${Uri.encodeComponent(slug)}/views/',
      const {},
    );
  }

  Uri? inspectionWhatsAppUri({
    required RentalListing listing,
    required String whatsappNumber,
    required String guestName,
    required String email,
    required String phone,
    required DateTime preferredDate,
    required String message,
  }) {
    final recipient = whatsappNumber.replaceAll(RegExp(r'\D'), '');
    if (recipient.isEmpty) return null;
    final details = [
      'Inspection request',
      'Property: ${listing.title}',
      'Owner / landlord: ${listing.ownerName.isEmpty ? 'Not specified' : listing.ownerName}',
      'Location: ${listing.location}',
      if (listing.description.isNotEmpty)
        'Property details: ${listing.description}',
      'Listing type: ${listing.transactionType == 'sale' ? 'For sale' : 'For rent'}',
      if (listing.propertyType.isNotEmpty)
        'Property type: ${listing.propertyType}',
      if (listing.bedrooms > 0) 'Bedrooms: ${listing.bedrooms}',
      if (listing.bathrooms > 0) 'Bathrooms: ${listing.bathrooms}',
      if (listing.transactionType == 'sale')
        'Asking price: ${_naira.format(listing.salePrice)}'
      else
        'Rent: ${_naira.format(listing.monthlyRent)} approx. per month',
      'Preferred inspection date: ${DateFormat('EEE, d MMM yyyy').format(preferredDate)}',
      'Customer: $guestName',
      'Customer email: $email',
      'Customer phone: $phone',
      if (message.isNotEmpty) 'Message: $message',
    ].join('\n');
    return Uri.https('wa.me', '/$recipient', {'text': details});
  }

  Future<bool> prepareWhatsAppWindow() {
    final prepareWindow = _whatsappWindowPreparer;
    if (prepareWindow != null) return prepareWindow();
    if (!kIsWeb) return Future.value(true);
    final window = whatsapp_window.openWhatsAppWindow();
    if (window == null) return Future.value(false);
    _whatsappWindow = window;
    return Future.value(true);
  }

  Future<bool> launchWhatsApp(Uri uri) async {
    final launcher = _whatsappLauncher;
    if (launcher != null) return launcher(uri);
    if (kIsWeb) {
      final window = _whatsappWindow;
      _whatsappWindow = null;
      if (window == null || window.closed) return false;
      window.navigate(uri.toString());
      return true;
    }
    return launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  void dispose() => _client.close();
}

class RentalHomePage extends StatefulWidget {
  const RentalHomePage({
    super.key,
    this.api,
    this.landProperties = false,
    this.initialListingSlug,
    this.initialPaymentReference,
  });

  final RentalApi? api;
  final bool landProperties;
  final String? initialListingSlug;
  final String? initialPaymentReference;

  @override
  State<RentalHomePage> createState() => _RentalHomePageState();
}

class _RentalHomePageState extends State<RentalHomePage> {
  static const _listingsPerPage = 5;

  final _locationController = TextEditingController();
  final _cityController = TextEditingController();
  final _resultsHeaderKey = GlobalKey();
  late final RentalApi _api;
  List<RentalListing> _listings = const [];
  List<String> _cities = const [];
  RentalListing? _sharedListing;
  String _budget = '';
  String _transactionType = 'all';
  String? _error;
  bool _loading = true;
  int _currentPage = 0;
  bool _paymentCallbackHandled = false;

  @override
  void initState() {
    super.initState();
    _api = widget.api ?? RentalApi();
    _loadListings();
  }

  @override
  void dispose() {
    _api.dispose();
    _locationController.dispose();
    _cityController.dispose();
    super.dispose();
  }

  Future<void> _loadListings() async {
    setState(() {
      _loading = true;
      _error = null;
      _currentPage = 0;
    });
    try {
      final result = await _api.loadListings(
        category: widget.landProperties ? 'land' : 'home',
        transactionType: widget.landProperties ? _transactionType : 'rent',
        location: _locationController.text.trim(),
        city: _cityController.text.trim(),
        budget: _budget,
      );
      if (mounted) {
        final matchingListings = result.listings.where(
          (listing) => listing.slug == widget.initialListingSlug,
        );
        final sharedListing = matchingListings.isEmpty
            ? null
            : matchingListings.first;
        setState(() {
          _listings = result.listings;
          _cities = result.cities;
          _sharedListing = sharedListing;
        });
        if (sharedListing != null) {
          unawaited(_recordListingView(sharedListing.slug));
          if (widget.initialPaymentReference != null &&
              !_paymentCallbackHandled) {
            _paymentCallbackHandled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                unawaited(
                  _showInspectionRequest(
                    sharedListing,
                    initialPaymentReference: widget.initialPaymentReference,
                  ),
                );
              }
            });
          }
        }
      }
    } on RentalApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Could not load ${widget.landProperties ? 'properties' : 'homes'}. Please try again shortly.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _recordListingView(String slug) async {
    try {
      await _api.recordListingView(slug);
    } catch (error) {
      debugPrint('Could not record rental listing view for $slug: $error');
    }
  }

  Future<void> _showPropertyRequest() async {
    final message = await showDialog<String>(
      context: context,
      builder: (_) => _PropertyRequestDialog(
        api: _api,
        landProperties: widget.landProperties,
      ),
    );
    if (message != null && mounted) _showMessage(message);
  }

  Future<void> _showInspectionRequest(
    RentalListing listing, {
    String? initialPaymentReference,
  }) async {
    final payment = await showDialog<InspectionPaymentAuthorization>(
      context: context,
      builder: (_) => _InspectionPaymentDialog(
        api: _api,
        listing: listing,
        initialPaymentReference: initialPaymentReference,
      ),
    );
    if (payment == null || !mounted) return;
    final message = await showDialog<String>(
      context: context,
      builder: (_) =>
          _InspectionDialog(api: _api, listing: listing, payment: payment),
    );
    if (message != null && mounted) _showMessage(message);
  }

  Future<void> _shareListing(RentalListing listing) async {
    final link = rentalListingShareUri(
      baseUri: Uri.base,
      landProperties: widget.landProperties,
      slug: listing.slug,
      proxyPrefix: _rentalProxyPrefix,
    );
    await Clipboard.setData(ClipboardData(text: link.toString()));
    if (mounted) _showMessage('Share link copied to clipboard.');
  }

  void _showMessage(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _showInstallInstructions() => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Add NaijaRooms to your home screen'),
      content: const SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'iPhone or iPad',
              style: TextStyle(fontWeight: FontWeight.w700),
            ),
            SizedBox(height: 6),
            Text(
              'Open this page in Safari, tap Share, choose Add to Home Screen, then tap Add. If you opened it inside another app, choose Open in Safari first.',
            ),
            SizedBox(height: 16),
            Text('Android', style: TextStyle(fontWeight: FontWeight.w700)),
            SizedBox(height: 6),
            Text(
              'Open this page in Chrome, tap the menu (⋮), then choose Install app or Add to Home screen.',
            ),
            SizedBox(height: 16),
            Text(
              'Open NaijaRooms from the new home-screen icon to use it without the browser address bar. Paystack may still show browser controls during secure checkout.',
              style: TextStyle(color: _muted),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Got it'),
        ),
      ],
    ),
  );

  void _changePage(int page) {
    if (page == _currentPage) return;
    setState(() => _currentPage = page);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final headerContext = _resultsHeaderKey.currentContext;
      if (headerContext == null) return;
      unawaited(
        Scrollable.ensureVisible(
          headerContext,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  Widget _buildPagination() {
    final totalItems = _listings.length;
    final pageCount = (totalItems / _listingsPerPage).ceil();
    final firstItem = _currentPage * _listingsPerPage + 1;
    final lastItem = (firstItem + _listingsPerPage - 1).clamp(0, totalItems);
    final itemLabel = widget.landProperties ? 'properties' : 'homes';

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 10,
            children: [
              Text(
                'Showing $firstItem–$lastItem of $totalItems $itemLabel',
                style: const TextStyle(color: _muted, fontSize: 13),
              ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 4,
                children: [
                  IconButton(
                    tooltip: 'Previous page',
                    onPressed: _currentPage == 0
                        ? null
                        : () => _changePage(_currentPage - 1),
                    icon: const Icon(Icons.chevron_left_rounded),
                  ),
                  for (var page = 0; page < pageCount; page++)
                    Tooltip(
                      message: 'Page ${page + 1}',
                      child: TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(36, 38),
                          padding: EdgeInsets.zero,
                          foregroundColor: page == _currentPage
                              ? Colors.white
                              : _teal,
                          backgroundColor: page == _currentPage
                              ? _teal
                              : Colors.transparent,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9),
                          ),
                        ),
                        onPressed: () => _changePage(page),
                        child: Text('${page + 1}'),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Next page',
                    onPressed: _currentPage >= pageCount - 1
                        ? null
                        : () => _changePage(_currentPage + 1),
                    icon: const Icon(Icons.chevron_right_rounded),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final firstListingIndex = _currentPage * _listingsPerPage;
    final pageListings = _listings
        .skip(firstListingIndex)
        .take(_listingsPerPage)
        .toList();

    return Scaffold(
      body: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(child: _buildHeader()),
          SliverPersistentHeader(
            pinned: true,
            delegate: _FixedHeaderDelegate(
              height: MediaQuery.sizeOf(context).width < 532 ? 100 : 116,
              child: _buildCategoryBar(),
            ),
          ),
          if (widget.initialListingSlug != null) ...[
            if (_error != null)
              SliverToBoxAdapter(child: _buildError())
            else if (_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_sharedListing == null)
              SliverToBoxAdapter(child: _buildSharedListingUnavailable())
            else
              SliverToBoxAdapter(
                child: _ListingDetails(
                  listing: _sharedListing!,
                  onShare: () => _shareListing(_sharedListing!),
                  onRequestViewing: () =>
                      _showInspectionRequest(_sharedListing!),
                  onBackToBrowse: () =>
                      _openInternal(widget.landProperties ? '/land' : '/'),
                ),
              ),
          ] else ...[
            SliverToBoxAdapter(child: _buildHero()),
            SliverToBoxAdapter(child: _buildResultsHeader()),
            if (_error != null)
              SliverToBoxAdapter(child: _buildError())
            else if (_loading)
              const SliverFillRemaining(
                hasScrollBody: false,
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_listings.isEmpty)
              SliverToBoxAdapter(child: _buildEmptyState())
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                sliver: SliverLayoutBuilder(
                  builder: (context, constraints) {
                    final width = constraints.crossAxisExtent;
                    final columns = width >= 1040
                        ? 3
                        : width >= 680
                        ? 2
                        : 1;
                    return SliverGrid(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: columns,
                        crossAxisSpacing: 18,
                        mainAxisSpacing: 18,
                        mainAxisExtent: 500,
                      ),
                      delegate: SliverChildBuilderDelegate(
                        (context, index) => _ListingCard(
                          listing: pageListings[index],
                          onShare: pageListings[index].slug.isEmpty
                              ? null
                              : () => _shareListing(pageListings[index]),
                          onRequestViewing: () =>
                              _showInspectionRequest(pageListings[index]),
                        ),
                        childCount: pageListings.length,
                      ),
                    );
                  },
                ),
              ),
            if (_error == null && !_loading && _listings.isNotEmpty)
              SliverToBoxAdapter(child: _buildPagination()),
            SliverToBoxAdapter(child: _buildInfo()),
            SliverToBoxAdapter(child: _buildFooter()),
          ],
        ],
      ),
    );
  }

  Widget _buildSharedListingUnavailable() => Center(
    child: Container(
      constraints: const BoxConstraints(maxWidth: 620),
      margin: const EdgeInsets.all(24),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          const Icon(Icons.home_work_outlined, color: _teal, size: 42),
          const SizedBox(height: 12),
          const Text(
            'This listing is no longer available.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: _navy,
              fontSize: 19,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Browse other reviewed listings on NaijaRooms.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _muted),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: () =>
                _openInternal(widget.landProperties ? '/land' : '/'),
            child: const Text('Browse listings'),
          ),
        ],
      ),
    ),
  );

  Widget _buildHeader() => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 460;
      return Container(
        decoration: const BoxDecoration(
          color: _navy,
          border: Border(bottom: BorderSide(color: Color(0xFF244F5D))),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 20,
          vertical: 15,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1240),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: _gold,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.home_outlined,
                    color: Color(0xFF082A55),
                    size: 30,
                  ),
                ),
                const SizedBox(width: 12),
                Semantics(
                  label: 'NaijaRooms',
                  child: ExcludeSemantics(
                    child: Text.rich(
                      TextSpan(
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: compact ? 20 : 27,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -1.1,
                        ),
                        children: const [
                          TextSpan(text: 'NaijaRooms'),
                          TextSpan(
                            text: '.',
                            style: TextStyle(color: Color(0xFFE53950)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const Spacer(),
                Tooltip(
                  message: 'Install NaijaRooms',
                  child: IconButton(
                    onPressed: _showInstallInstructions,
                    icon: const Icon(Icons.install_mobile_outlined, size: 19),
                    color: const Color(0xFFC1D5D9),
                  ),
                ),
                Tooltip(
                  message: 'Owner sign in',
                  child: IconButton(
                    onPressed: () => _openInternal('/accounts/login/'),
                    icon: const Icon(Icons.lock_outline, size: 19),
                    color: const Color(0xFFC1D5D9),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  Widget _buildCategoryBar() => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
    decoration: const BoxDecoration(
      color: Colors.white,
      border: Border(bottom: BorderSide(color: _line)),
    ),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 850),
        child: Row(
          children: [
            Expanded(
              child: _RoomsCategoryTab(
                label: 'Hotels',
                icon: Icons.bed_outlined,
                onTap: () => _openExternal('$_mainAppUrl/'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _RoomsCategoryTab(
                label: 'Apartment',
                icon: Icons.apartment_outlined,
                onTap: () => _openExternal('$_mainAppUrl/apartment'),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: _RoomsCategoryTab(
                  label: 'Homes',
                  icon: Icons.home_outlined,
                  selected: !widget.landProperties,
                  onTap: widget.landProperties
                      ? () => _openInternal('/')
                      : null,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _RoomsCategoryTab(
                label: 'Land/Properties',
                icon: Icons.map_outlined,
                selected: widget.landProperties,
                onTap: widget.landProperties
                    ? null
                    : () => _openInternal('/land'),
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Future<void> _openExternal(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, webOnlyWindowName: '_self');
    } else if (mounted) {
      _showMessage('Unable to open that page.');
    }
  }

  Future<void> _openInternal(String path) async {
    final uri = Uri.base.resolve('$_rentalProxyPrefix$path');
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, webOnlyWindowName: '_self');
    } else if (mounted) {
      _showMessage('Unable to open that page.');
    }
  }

  Widget _buildHero() => Container(
    color: const Color(0xFFF8FAFB),
    padding: const EdgeInsets.fromLTRB(20, 42, 20, 30),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.landProperties
                  ? 'Find land and properties'
                  : 'Find your next home',
              style: TextStyle(
                color: _navy,
                fontSize: MediaQuery.sizeOf(context).width < 520 ? 30 : 42,
                height: 1.12,
                fontWeight: FontWeight.w700,
                letterSpacing: MediaQuery.sizeOf(context).width < 520
                    ? -0.7
                    : -1.5,
              ),
            ),
            const SizedBox(height: 10),
            Text(
              widget.landProperties
                  ? 'Explore land and properties for rent or sale, reviewed by NaijaRooms.'
                  : 'Choose from homes available for rent, reviewed by NaijaRooms.',
              style: const TextStyle(color: _muted, fontSize: 17, height: 1.5),
            ),
            const SizedBox(height: 18),
            _buildListingBanner(),
            const SizedBox(height: 24),
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: Colors.white,
                border: Border.all(color: _line),
                borderRadius: BorderRadius.circular(18),
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 720;
                  final budgetItems = _budgetOptions();
                  final fields = [
                    TextField(
                      controller: _locationController,
                      decoration: const InputDecoration(
                        labelText: 'Location / area',
                        hintText: 'e.g. Lekki, Ibadan',
                        prefixIcon: Icon(Icons.search),
                      ),
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: _cities.contains(_cityController.text)
                          ? _cityController.text
                          : '',
                      decoration: const InputDecoration(
                        labelText: 'City',
                        prefixIcon: Icon(Icons.location_city_outlined),
                      ),
                      items: [
                        const DropdownMenuItem(
                          value: '',
                          child: Text('Any city'),
                        ),
                        for (final city in _cities)
                          DropdownMenuItem(value: city, child: Text(city)),
                      ],
                      onChanged: (value) => _cityController.text = value ?? '',
                    ),
                    if (widget.landProperties)
                      DropdownButtonFormField<String>(
                        isExpanded: true,
                        initialValue: _transactionType,
                        decoration: const InputDecoration(
                          labelText: 'Listing type',
                          prefixIcon: Icon(Icons.sell_outlined),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: 'all',
                            child: Text('Rent or sale'),
                          ),
                          DropdownMenuItem(
                            value: 'rent',
                            child: Text('For rent'),
                          ),
                          DropdownMenuItem(
                            value: 'sale',
                            child: Text('For sale'),
                          ),
                        ],
                        onChanged: (value) => setState(() {
                          _transactionType = value ?? 'all';
                          _budget = '';
                        }),
                      ),
                    DropdownButtonFormField<String>(
                      isExpanded: true,
                      initialValue: _budget,
                      decoration: InputDecoration(
                        labelText: widget.landProperties
                            ? 'Maximum price'
                            : 'Maximum monthly rent',
                        prefixIcon: Icon(Icons.payments_outlined),
                      ),
                      items: budgetItems,
                      onChanged: (value) =>
                          setState(() => _budget = value ?? ''),
                    ),
                  ];
                  return Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final field in fields)
                        SizedBox(
                          width: compact
                              ? constraints.maxWidth
                              : (constraints.maxWidth - 220) / fields.length,
                          child: field,
                        ),
                      FilledButton.icon(
                        onPressed: _loadListings,
                        icon: const Icon(Icons.search),
                        label: Text(
                          widget.landProperties
                              ? 'Search properties'
                              : 'Search homes',
                        ),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(180, 56),
                          backgroundColor: _teal,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );

  Widget _buildListingBanner() => Container(
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: _navy,
      borderRadius: BorderRadius.circular(16),
    ),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 620;
        final copy = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.landProperties
                  ? 'Own land or property?'
                  : 'Own a home for rent?',
              style: TextStyle(
                color: Colors.white,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              widget.landProperties
                  ? 'Apply to list your land or property with NaijaRooms.'
                  : 'Apply to list your home with NaijaRooms.',
              style: TextStyle(color: Color(0xFFD7E4E6), fontSize: 13),
            ),
          ],
        );
        final button = FilledButton(
          onPressed: _showPropertyRequest,
          style: FilledButton.styleFrom(
            backgroundColor: _gold,
            foregroundColor: _navy,
          ),
          child: Text(
            widget.landProperties
                ? 'List land/property'
                : 'List a home for rent',
          ),
        );
        return compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [copy, const SizedBox(height: 12), button],
              )
            : Row(
                children: [
                  Expanded(child: copy),
                  const SizedBox(width: 16),
                  button,
                ],
              );
      },
    ),
  );

  List<DropdownMenuItem<String>> _budgetOptions() {
    if (!widget.landProperties) {
      return const [
        DropdownMenuItem(value: '', child: Text('Any budget')),
        DropdownMenuItem(value: '30000', child: Text('Up to ₦30,000')),
        DropdownMenuItem(value: '50000', child: Text('Up to ₦50,000')),
        DropdownMenuItem(value: '100000', child: Text('Up to ₦100,000')),
        DropdownMenuItem(value: '250000', child: Text('Up to ₦250,000')),
        DropdownMenuItem(value: '500000', child: Text('Up to ₦500,000')),
      ];
    }
    if (_transactionType == 'rent') {
      return const [
        DropdownMenuItem(value: '', child: Text('Any budget')),
        DropdownMenuItem(value: '30000', child: Text('Up to ₦30,000 / month')),
        DropdownMenuItem(value: '50000', child: Text('Up to ₦50,000 / month')),
        DropdownMenuItem(
          value: '100000',
          child: Text('Up to ₦100,000 / month'),
        ),
        DropdownMenuItem(
          value: '250000',
          child: Text('Up to ₦250,000 / month'),
        ),
        DropdownMenuItem(
          value: '500000',
          child: Text('Up to ₦500,000 / month'),
        ),
      ];
    }
    const prices = [
      1000000,
      5000000,
      10000000,
      25000000,
      50000000,
      100000000,
      250000000,
      500000000,
    ];
    return [
      const DropdownMenuItem(value: '', child: Text('Any price')),
      for (final price in prices)
        DropdownMenuItem(
          value: '$price',
          child: Text('Up to ${_naira.format(price)}'),
        ),
    ];
  }

  Widget _buildResultsHeader() => Padding(
    key: _resultsHeaderKey,
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 18),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.landProperties
                        ? 'Land and properties'
                        : 'Homes available for rent',
                    style: const TextStyle(
                      color: _navy,
                      fontSize: 25,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    widget.landProperties
                        ? 'Haidware-reviewed properties for rent or sale.'
                        : 'Haidware-reviewed listings. Rent is shown as an approximate monthly equivalent.',
                    style: const TextStyle(color: _muted, fontSize: 13),
                  ),
                ],
              ),
            ),
            if (!_loading)
              Chip(
                label: Text(
                  '${_listings.length} ${widget.landProperties ? 'properties' : 'homes'}',
                ),
                backgroundColor: _pale,
                side: BorderSide.none,
              ),
          ],
        ),
      ),
    ),
  );

  Widget _buildError() => Center(
    child: Container(
      constraints: const BoxConstraints(maxWidth: 700),
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF2F0),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: [
          Text(_error!, textAlign: TextAlign.center),
          const SizedBox(height: 12),
          OutlinedButton(onPressed: _loadListings, child: const Text('Retry')),
        ],
      ),
    ),
  );

  Widget _buildEmptyState() => Center(
    child: Container(
      constraints: const BoxConstraints(maxWidth: 550),
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 28),
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(18),
        color: Colors.white,
      ),
      child: Column(
        children: [
          const Icon(Icons.home_work_outlined, color: _teal, size: 42),
          const SizedBox(height: 12),
          Text(
            'No reviewed ${widget.landProperties ? 'properties' : 'homes'} match your search yet',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 8),
          const Text(
            'Try another location or price. Only published properties are shown here.',
            textAlign: TextAlign.center,
            style: TextStyle(color: _muted, height: 1.5),
          ),
          TextButton(
            onPressed: () {
              _locationController.clear();
              _cityController.clear();
              setState(() => _budget = '');
              _loadListings();
            },
            child: const Text('Clear filters'),
          ),
        ],
      ),
    ),
  );

  Widget _buildInfo() => Container(
    padding: const EdgeInsets.fromLTRB(20, 30, 20, 35),
    child: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1100),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final cards = [
              _InfoCard(
                title: widget.landProperties
                    ? 'How NaijaRooms reviews properties'
                    : 'How NaijaRooms works',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _StepText(
                      widget.landProperties
                          ? 'Owners share land/property details and contact information.'
                          : 'Owners share the address, property type and contact number.',
                    ),
                    _StepText(
                      widget.landProperties
                          ? 'NaijaRooms contacts owners to verify the property.'
                          : 'NaijaRooms contacts the owner and visits to verify the home.',
                    ),
                    _StepText(
                      widget.landProperties
                          ? 'Verified land/property details are reviewed for listing.'
                          : 'NaijaRooms handles property photos and prepares listing details.',
                    ),
                    _StepText(
                      'The verified listing is reviewed before it is published.',
                    ),
                  ],
                ),
              ),
              if (widget.landProperties)
                _InfoCard(
                  title: 'Own a property?',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Send your land or property details to the NaijaRooms admin for review and verification.',
                        style: TextStyle(color: _muted, height: 1.5),
                      ),
                      const SizedBox(height: 14),
                      FilledButton(
                        onPressed: _showPropertyRequest,
                        style: FilledButton.styleFrom(backgroundColor: _teal),
                        child: const Text('List land/property'),
                      ),
                      TextButton(
                        onPressed: () => _openInternal('/'),
                        child: const Text('Browse homes for rent →'),
                      ),
                    ],
                  ),
                ),
            ];
            return Wrap(
              spacing: 18,
              runSpacing: 18,
              children: [
                for (final card in cards)
                  SizedBox(
                    width: constraints.maxWidth < 700
                        ? constraints.maxWidth
                        : cards.length == 1
                        ? constraints.maxWidth
                        : (constraints.maxWidth - 18) / 2,
                    child: card,
                  ),
              ],
            );
          },
        ),
      ),
    ),
  );

  Widget _buildFooter() => Container(
    padding: const EdgeInsets.all(22),
    decoration: const BoxDecoration(
      border: Border(top: BorderSide(color: _line)),
    ),
    child: const Text(
      '© NaijaRooms. Home rental made clearer. Only Haidware-reviewed listings are displayed.',
      textAlign: TextAlign.center,
      style: TextStyle(color: _muted, fontSize: 12),
    ),
  );
}

class _RoomsCategoryTab extends StatelessWidget {
  const _RoomsCategoryTab({
    required this.label,
    required this.icon,
    this.selected = false,
    this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: onTap != null,
    selected: selected,
    child: LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 120;
        return Material(
          color: selected ? const Color(0xFF1B6578) : const Color(0xFFF1F6F6),
          borderRadius: BorderRadius.circular(compact ? 14 : 18),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: SizedBox(
              height: compact ? 72 : 88,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 8),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: compact ? 19 : 23,
                      color: selected ? Colors.white : const Color(0xFF485B60),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      style: TextStyle(
                        color: selected
                            ? Colors.white
                            : const Color(0xFF485B60),
                        fontSize: compact ? 10 : 14,
                        height: 1.1,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

class _FixedHeaderDelegate extends SliverPersistentHeaderDelegate {
  const _FixedHeaderDelegate({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
    BuildContext context,
    double shrinkOffset,
    bool overlapsContent,
  ) => child;

  @override
  bool shouldRebuild(covariant _FixedHeaderDelegate oldDelegate) =>
      oldDelegate.height != height || oldDelegate.child != child;
}

class _ListingDetails extends StatelessWidget {
  const _ListingDetails({
    required this.listing,
    required this.onShare,
    required this.onRequestViewing,
    required this.onBackToBrowse,
  });

  final RentalListing listing;
  final VoidCallback onShare;
  final VoidCallback onRequestViewing;
  final VoidCallback onBackToBrowse;

  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      constraints: const BoxConstraints(maxWidth: 900),
      margin: const EdgeInsets.all(20),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: _line),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onBackToBrowse,
              icon: const Icon(Icons.arrow_back),
              label: const Text('Back to listings'),
            ),
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: _ListingMediaGallery(
              key: ValueKey(listing.slug),
              listing: listing,
              height: 360,
              onShare: onShare,
            ),
          ),
          const SizedBox(height: 18),
          Text(
            listing.priceLabel,
            style: const TextStyle(
              color: _navy,
              fontSize: 24,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            listing.title,
            style: const TextStyle(
              color: _navy,
              fontSize: 23,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (listing.location.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              listing.location,
              style: const TextStyle(color: _muted, fontSize: 15),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 16,
            runSpacing: 8,
            children: [
              if (listing.propertyType.isNotEmpty) Text(listing.propertyType),
              if (listing.bedrooms > 0) Text('${listing.bedrooms} bedrooms'),
              if (listing.bathrooms > 0) Text('${listing.bathrooms} bathrooms'),
            ],
          ),
          if (listing.description.isNotEmpty) ...[
            const SizedBox(height: 20),
            const Text(
              'About this property',
              style: TextStyle(
                color: _navy,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              listing.description,
              style: const TextStyle(color: _muted, height: 1.5),
            ),
          ],
          const SizedBox(height: 22),
          OutlinedButton(
            onPressed: onRequestViewing,
            child: const Text('Request Inspection'),
          ),
          const SizedBox(height: 10),
          const Text(
            'NaijaRooms uses an anonymous browser cookie to count unique listing visits.',
            style: TextStyle(color: _muted, fontSize: 11),
          ),
        ],
      ),
    ),
  );
}

class _ListingCard extends StatelessWidget {
  const _ListingCard({
    required this.listing,
    required this.onShare,
    required this.onRequestViewing,
  });

  final RentalListing listing;
  final VoidCallback? onShare;
  final VoidCallback onRequestViewing;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    clipBehavior: Clip.antiAlias,
    color: Colors.white,
    elevation: 1,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(16),
      side: const BorderSide(color: _line),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ListingMediaGallery(
          key: ValueKey(listing.slug),
          listing: listing,
          onShare: onShare,
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  listing.priceLabel,
                  style: const TextStyle(
                    color: _navy,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  listing.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: _navy,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  listing.location,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: _muted, fontSize: 12),
                ),
                const Spacer(),
                Wrap(
                  spacing: 12,
                  children: [
                    if (listing.propertyType.isNotEmpty)
                      Text(listing.propertyType),
                    if (listing.bedrooms > 0) Text('${listing.bedrooms} bed'),
                    if (listing.bathrooms > 0)
                      Text('${listing.bathrooms} bath'),
                  ],
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 5, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton(
                onPressed: onRequestViewing,
                child: const Text('Request Inspection'),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

class _ListingMediaGallery extends StatefulWidget {
  const _ListingMediaGallery({
    super.key,
    required this.listing,
    this.height = 185,
    this.onShare,
  });

  final RentalListing listing;
  final double height;
  final VoidCallback? onShare;

  @override
  State<_ListingMediaGallery> createState() => _ListingMediaGalleryState();
}

class _ListingMediaGalleryState extends State<_ListingMediaGallery> {
  VideoPlayerController? _videoController;
  bool _videoFailed = false;
  int _currentPage = 0;

  bool get _hasVideo => widget.listing.videoUrl.isNotEmpty;
  int get _itemCount => widget.listing.photos.length + (_hasVideo ? 1 : 0);

  Future<void> _playVideo() async {
    if (_videoFailed) return;
    var controller = _videoController;
    if (controller == null) {
      controller = VideoPlayerController.networkUrl(
        Uri.parse(widget.listing.videoUrl),
      );
      _videoController = controller;
      try {
        await controller.initialize();
      } on Object catch (error, stackTrace) {
        debugPrint('Could not load property video: $error\n$stackTrace');
        if (mounted) setState(() => _videoFailed = true);
        await controller.dispose();
        return;
      }
    }
    if (!mounted) return;
    setState(() {});
    await controller.play();
  }

  Future<void> _openFullscreen() async {
    final controller = _videoController;
    if (controller == null || !controller.value.isInitialized) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => _RentalFullscreenVideoPage(
          controller: controller,
          title: widget.listing.title,
        ),
      ),
    );
    if (mounted && controller.value.isInitialized) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    unawaited(_videoController?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: widget.height,
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (_itemCount == 0)
          const ColoredBox(
            color: _pale,
            child: Icon(Icons.home_outlined, color: _teal, size: 52),
          )
        else
          PageView.builder(
            itemCount: _itemCount,
            onPageChanged: (page) {
              _currentPage = page;
              if (_hasVideo && page != 0) {
                unawaited(_videoController?.pause());
              }
              setState(() {});
            },
            itemBuilder: (context, page) {
              if (_hasVideo && page == 0) return _buildVideo();
              final photoIndex = page - (_hasVideo ? 1 : 0);
              return Image.network(
                widget.listing.photos[photoIndex].image,
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => const ColoredBox(
                  color: _pale,
                  child: Icon(Icons.home_outlined, color: _teal, size: 52),
                ),
              );
            },
          ),
        if (_itemCount > 1)
          Positioned(
            right: 10,
            bottom: 10,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                child: Text(
                  '${_currentPage + 1}/$_itemCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        if (widget.onShare != null)
          Positioned(
            top: 10,
            left: 10,
            child: Material(
              color: Colors.white,
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: 'Copy share link',
                onPressed: widget.onShare,
                icon: const Icon(Icons.share_outlined, color: _navy),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _buildVideo() {
    final controller = _videoController;
    if (_videoFailed) {
      return const ColoredBox(
        color: _pale,
        child: Center(child: Text('Video unavailable')),
      );
    }
    if (controller == null || !controller.value.isInitialized) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: IconButton.filled(
            tooltip: 'Play property video',
            onPressed: _playVideo,
            icon: const Icon(Icons.play_arrow),
            iconSize: 36,
          ),
        ),
      );
    }
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: controller.value.aspectRatio,
              child: VideoPlayer(controller),
            ),
          ),
          Positioned(
            right: 8,
            top: 8,
            child: IconButton.filledTonal(
              tooltip: 'Expand video',
              onPressed: _openFullscreen,
              icon: const Icon(Icons.fullscreen),
            ),
          ),
          Positioned(
            left: 8,
            bottom: 8,
            child: ValueListenableBuilder<VideoPlayerValue>(
              valueListenable: controller,
              builder: (context, value, _) => IconButton.filledTonal(
                tooltip: value.isPlaying ? 'Pause video' : 'Play video',
                onPressed: () =>
                    value.isPlaying ? controller.pause() : controller.play(),
                icon: Icon(value.isPlaying ? Icons.pause : Icons.play_arrow),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RentalFullscreenVideoPage extends StatefulWidget {
  const _RentalFullscreenVideoPage({
    required this.controller,
    required this.title,
  });

  final VideoPlayerController controller;
  final String title;

  @override
  State<_RentalFullscreenVideoPage> createState() =>
      _RentalFullscreenVideoPageState();
}

class _RentalFullscreenVideoPageState
    extends State<_RentalFullscreenVideoPage> {
  @override
  void initState() {
    super.initState();
    unawaited(enterVideoFullscreen());
  }

  @override
  void dispose() {
    unawaited(exitVideoFullscreen());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    body: SafeArea(
      child: Stack(
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: widget.controller.value.aspectRatio,
              child: VideoPlayer(widget.controller),
            ),
          ),
          Positioned(
            left: 8,
            top: 8,
            child: IconButton(
              tooltip: 'Close full-screen video',
              color: Colors.white,
              onPressed: () => Navigator.of(context).pop(),
              icon: const Icon(Icons.close),
            ),
          ),
          Positioned(
            left: 56,
            top: 19,
            right: 56,
            child: Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white),
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: VideoProgressIndicator(
                widget.controller,
                allowScrubbing: true,
                colors: const VideoProgressColors(
                  playedColor: _gold,
                  bufferedColor: Colors.white38,
                  backgroundColor: Colors.white24,
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _InfoCard extends StatelessWidget {
  const _InfoCard({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minHeight: 220),
    padding: const EdgeInsets.all(20),
    decoration: BoxDecoration(
      color: Colors.white,
      border: Border.all(color: _line),
      borderRadius: BorderRadius.circular(16),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: _navy,
            fontSize: 18,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 12),
        child,
      ],
    ),
  );
}

class _StepText extends StatelessWidget {
  const _StepText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('•  ', style: TextStyle(color: _teal)),
        Expanded(
          child: Text(text, style: const TextStyle(color: _muted)),
        ),
      ],
    ),
  );
}

class _PropertyRequestDialog extends StatefulWidget {
  const _PropertyRequestDialog({
    required this.api,
    required this.landProperties,
  });

  final RentalApi api;
  final bool landProperties;

  @override
  State<_PropertyRequestDialog> createState() => _PropertyRequestDialogState();
}

class _PropertyRequestDialogState extends State<_PropertyRequestDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _phone = TextEditingController();
  final _address = TextEditingController();
  String _propertyType = 'house';
  bool _termsAccepted = false;
  bool _submitting = false;
  bool _requestSaved = false;
  Uri? _savedWhatsAppUrl;
  String? _savedMessage;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.landProperties) _propertyType = 'land';
  }

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate() || !_termsAccepted) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final canOpenWhatsApp =
          _requestSaved || await widget.api.prepareWhatsAppWindow();
      if (!_requestSaved) {
        final result = await widget.api.requestProperty(
          ownerName: _name.text.trim(),
          phone: _phone.text.trim(),
          propertyType: _propertyType,
          address: _address.text.trim(),
        );
        _requestSaved = true;
        _savedWhatsAppUrl = result.whatsappUrl;
        _savedMessage = result.message;
      }
      final opened =
          canOpenWhatsApp &&
          await widget.api.launchWhatsApp(_savedWhatsAppUrl!);
      if (opened && mounted) {
        Navigator.pop(context, _savedMessage);
      } else if (mounted) {
        setState(
          () => _error =
              'Your request was saved, but WhatsApp could not be opened. Tap Open WhatsApp to try again.',
        );
      }
    } on RentalApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = _requestSaved
              ? 'Your request was saved, but WhatsApp could not be opened. Tap Open WhatsApp to try again.'
              : 'Could not save your request. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.landProperties ? 'List land or property' : 'List a home for rent',
    ),
    content: SizedBox(
      width: 520,
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Share the details and we will save your request, then open a prepared WhatsApp message to the NaijaRooms admin. You must tap Send in WhatsApp.',
                style: TextStyle(color: _muted),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Your name'),
                validator: _required,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Phone number'),
                validator: _required,
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _propertyType,
                decoration: const InputDecoration(
                  labelText: 'Type of property to list',
                ),
                items: widget.landProperties
                    ? const [
                        DropdownMenuItem(
                          value: 'land',
                          child: Text('Land / plot'),
                        ),
                        DropdownMenuItem(
                          value: 'residential_land',
                          child: Text('Residential land'),
                        ),
                        DropdownMenuItem(
                          value: 'commercial_land',
                          child: Text('Commercial land'),
                        ),
                        DropdownMenuItem(
                          value: 'other',
                          child: Text('Other property'),
                        ),
                      ]
                    : const [
                        DropdownMenuItem(value: 'house', child: Text('House')),
                        DropdownMenuItem(
                          value: 'apartment',
                          child: Text('Apartment / flat'),
                        ),
                        DropdownMenuItem(
                          value: 'duplex',
                          child: Text('Duplex'),
                        ),
                        DropdownMenuItem(
                          value: 'bungalow',
                          child: Text('Bungalow'),
                        ),
                        DropdownMenuItem(
                          value: 'room',
                          child: Text('Room / self-contained'),
                        ),
                        DropdownMenuItem(value: 'other', child: Text('Other')),
                      ],
                onChanged: (value) =>
                    setState(() => _propertyType = value ?? 'house'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _address,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Property address or location',
                  hintText: 'Street/plot, area, city and state',
                ),
                validator: _required,
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _termsAccepted,
                onChanged: (value) =>
                    setState(() => _termsAccepted = value ?? false),
                title: Text(
                  widget.landProperties
                      ? 'I own or am authorized to represent this land/property, and I agree NaijaRooms may contact me and visit to verify it. I understand this does not guarantee publication.'
                      : 'I own or am authorized to represent this property, it is available for rent, and I agree NaijaRooms may contact me and visit to verify it. I understand this does not guarantee publication.',
                  style: TextStyle(fontSize: 12),
                ),
                controlAffinity: ListTileControlAffinity.leading,
              ),
              if (!_termsAccepted && _error == 'Accept the verification terms.')
                const Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Accept the verification terms.',
                    style: TextStyle(color: Colors.red, fontSize: 12),
                  ),
                ),
              if (_error != null && _error != 'Accept the verification terms.')
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Colors.red),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _submitting ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _submitting
            ? null
            : () {
                if (_requestSaved) {
                  _submit();
                  return;
                }
                if (!_termsAccepted) {
                  setState(() => _error = 'Accept the verification terms.');
                  return;
                }
                _submit();
              },
        child: Text(
          _submitting
              ? 'Opening WhatsApp…'
              : _requestSaved
              ? 'Open WhatsApp'
              : 'Send request',
        ),
      ),
    ],
  );
}

class _InspectionPaymentDialog extends StatefulWidget {
  const _InspectionPaymentDialog({
    required this.api,
    required this.listing,
    this.initialPaymentReference,
  });

  final RentalApi api;
  final RentalListing listing;
  final String? initialPaymentReference;

  @override
  State<_InspectionPaymentDialog> createState() =>
      _InspectionPaymentDialogState();
}

class _InspectionPaymentDialogState extends State<_InspectionPaymentDialog> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  InspectionPaymentCheckout? _checkout;
  Timer? _verificationTimer;
  bool _verificationInFlight = false;
  bool _submitting = false;
  String? _error;
  String? _message;

  @override
  void initState() {
    super.initState();
    if (widget.initialPaymentReference != null) {
      _message =
          'Confirming your payment with Paystack. The inspection form will open automatically once confirmed.';
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _startAutomaticVerification();
        unawaited(_verifyPayment());
      });
    }
  }

  @override
  void dispose() {
    _verificationTimer?.cancel();
    _email.dispose();
    super.dispose();
  }

  Future<void> _openCheckout() async {
    final checkout = _checkout;
    if (checkout == null) {
      if (!_formKey.currentState!.validate()) return;
      setState(() {
        _submitting = true;
        _error = null;
        _message = null;
      });
      try {
        final initialized = await widget.api.initializeInspectionPayment(
          listing: widget.listing,
          email: _email.text.trim(),
        );
        if (!mounted) return;
        setState(() => _checkout = initialized);
      } on RentalApiException catch (error) {
        if (mounted) setState(() => _error = error.message);
        return;
      } catch (error, stackTrace) {
        debugPrint(
          'Starting Paystack inspection checkout failed: $error\n$stackTrace',
        );
        if (mounted) {
          setState(
            () =>
                _error = 'Could not start Paystack checkout. Please try again.',
          );
        }
        return;
      } finally {
        if (mounted) setState(() => _submitting = false);
      }
    }

    final activeCheckout = _checkout;
    if (activeCheckout == null || !mounted) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final opened = await widget.api.launchPaystackCheckout(
        activeCheckout.authorizationUrl,
      );
      if (!mounted) return;
      setState(() {
        _message = opened
            ? 'Waiting for Paystack to confirm. You will return to the inspection form automatically once payment succeeds.'
            : null;
        _error = opened
            ? null
            : 'Could not open Paystack checkout. Please try again.';
      });
      if (opened) _startAutomaticVerification();
    } catch (error, stackTrace) {
      debugPrint('Opening Paystack checkout failed: $error\n$stackTrace');
      if (mounted) {
        setState(
          () => _error = 'Could not open Paystack checkout. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  void _startAutomaticVerification() {
    _verificationTimer?.cancel();
    _verificationTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => unawaited(_verifyPayment()),
    );
  }

  Future<void> _verifyPayment() async {
    final reference = widget.initialPaymentReference ?? _checkout?.reference;
    if (reference == null || _verificationInFlight || !mounted) return;
    _verificationInFlight = true;
    try {
      final email = _email.text.trim();
      final verifiedEmail = await widget.api.verifyInspectionPayment(
        listing: widget.listing,
        email: email.isEmpty ? null : email,
        reference: reference,
      );
      if (verifiedEmail != null && mounted) {
        _verificationTimer?.cancel();
        Navigator.pop(
          context,
          InspectionPaymentAuthorization(
            reference: reference,
            email: verifiedEmail,
          ),
        );
      }
    } on RentalApiException catch (error) {
      if (mounted) {
        setState(() {
          _error = error.message;
          _message =
              'We will keep checking automatically while you complete payment.';
        });
      }
    } catch (error, stackTrace) {
      debugPrint(
        'Verifying Paystack inspection payment failed: $error\n$stackTrace',
      );
      if (mounted) {
        setState(
          () => _error =
              'Could not check payment status. We will keep trying automatically.',
        );
      }
    } finally {
      _verificationInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Pay inspection request fee'),
    content: SizedBox(
      width: 520,
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${widget.listing.title} · ${widget.listing.city}, ${widget.listing.state}',
                style: const TextStyle(color: _muted),
              ),
              const SizedBox(height: 8),
              Text(
                'Owner / landlord: ${widget.listing.ownerName.isEmpty ? 'Contact the property owner or landlord via WhatsApp' : widget.listing.ownerName}',
                style: const TextStyle(color: _muted),
              ),
              const SizedBox(height: 12),
              if (widget.initialPaymentReference == null) ...[
                const Text(
                  'Pay the ₦5,000 inspection request fee with Paystack. It is refundable only if NaijaRooms confirms the property is unavailable while it remains listed; otherwise, it is non-refundable. After payment is confirmed, you can fill in your viewing details and continue to WhatsApp.',
                  style: TextStyle(color: _muted),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email address'),
                  validator: (value) {
                    final email = value?.trim() ?? '';
                    if (email.isEmpty) return 'Enter your email address.';
                    if (!email.contains('@')) {
                      return 'Enter a valid email address.';
                    }
                    return null;
                  },
                ),
              ],
              if (_message != null) ...[
                const SizedBox(height: 12),
                Text(_message!, style: const TextStyle(color: _teal)),
              ],
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _submitting ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      if (_checkout != null && _error != null)
        TextButton(
          onPressed: _submitting ? null : _openCheckout,
          child: const Text('Try Paystack again'),
        ),
      if (_checkout == null && widget.initialPaymentReference == null)
        FilledButton(
          onPressed: _submitting ? null : _openCheckout,
          child: Text(
            _submitting ? 'Please wait…' : 'Pay ₦5,000 with Paystack',
          ),
        ),
    ],
  );
}

class _InspectionDialog extends StatefulWidget {
  const _InspectionDialog({
    required this.api,
    required this.listing,
    required this.payment,
  });

  final RentalApi api;
  final RentalListing listing;
  final InspectionPaymentAuthorization payment;

  @override
  State<_InspectionDialog> createState() => _InspectionDialogState();
}

class _InspectionDialogState extends State<_InspectionDialog> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  late final _email = TextEditingController(text: widget.payment.email);
  final _phone = TextEditingController();
  final _date = TextEditingController();
  final _message = TextEditingController();
  DateTime? _preferredDate;
  Uri? _savedWhatsAppUri;
  String? _savedMessage;
  bool _requestSaved = false;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _phone.dispose();
    _date.dispose();
    _message.dispose();
    super.dispose();
  }

  Future<void> _selectDate() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final selected = await showDatePicker(
      context: context,
      initialDate: _preferredDate ?? today,
      firstDate: today,
      lastDate: DateTime(today.year + 2, today.month, today.day),
    );
    if (selected == null || !mounted) return;
    setState(() {
      _preferredDate = selected;
      _date.text = DateFormat('EEE, d MMM yyyy').format(selected);
    });
  }

  Future<void> _openWhatsApp() async {
    final uri = _savedWhatsAppUri;
    if (uri == null) return;
    try {
      final opened = await widget.api.launchWhatsApp(uri);
      if (opened && mounted) {
        Navigator.pop(
          context,
          _savedMessage ??
              'Inspection request saved. Review and send the prepared WhatsApp message.',
        );
      } else if (mounted) {
        setState(() => _error = 'WhatsApp did not open. Please try again.');
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'WhatsApp could not be opened. Please try again.',
        );
      }
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final canOpenWhatsApp = await widget.api.prepareWhatsAppWindow();
      final result = await widget.api.requestInspection(
        listing: widget.listing,
        paymentReference: widget.payment.reference,
        guestName: _name.text.trim(),
        email: _email.text.trim(),
        phone: _phone.text.trim(),
        preferredDate: DateFormat('yyyy-MM-dd').format(_preferredDate!),
        message: _message.text.trim(),
      );
      _requestSaved = true;
      _savedMessage = result.message;
      _savedWhatsAppUri = widget.api.inspectionWhatsAppUri(
        listing: widget.listing,
        whatsappNumber: result.whatsappNumber,
        guestName: _name.text.trim(),
        email: _email.text.trim(),
        phone: _phone.text.trim(),
        preferredDate: _preferredDate!,
        message: _message.text.trim(),
      );
      if (_savedWhatsAppUri == null) {
        if (mounted) {
          setState(
            () => _error =
                'The landlord WhatsApp number is invalid. Please contact NaijaRooms.',
          );
        }
        return;
      }
      if (canOpenWhatsApp) {
        await _openWhatsApp();
      } else if (mounted) {
        setState(
          () => _error =
              'Your request was saved, but WhatsApp could not be opened. Tap Open WhatsApp to try again.',
        );
      }
    } on RentalApiException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = _savedWhatsAppUri == null
              ? 'Could not save your request. Please try again.'
              : 'Your request was saved, but WhatsApp could not be opened. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Request Inspection'),
    content: SizedBox(
      width: 520,
      child: Form(
        key: _formKey,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${widget.listing.title} · ${widget.listing.city}, ${widget.listing.state}',
                style: const TextStyle(color: _muted),
              ),
              const SizedBox(height: 8),
              Text(
                'Owner / landlord: ${widget.listing.ownerName.isEmpty ? 'Contact the property owner or landlord via WhatsApp' : widget.listing.ownerName}',
                style: const TextStyle(color: _muted),
              ),
              const SizedBox(height: 8),
              const Text(
                'We will save your request and open a prepared WhatsApp message to the landlord. You must tap Send in WhatsApp; nothing is sent automatically.',
                style: TextStyle(color: _muted),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'Full name'),
                validator: _required,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _email,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(labelText: 'Email address'),
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return 'Enter your email address.';
                  }
                  if (!value.contains('@')) {
                    return 'Enter a valid email address.';
                  }
                  return null;
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Phone / WhatsApp',
                ),
                validator: _required,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _date,
                readOnly: true,
                onTap: _selectDate,
                decoration: const InputDecoration(
                  labelText: 'Preferred inspection date',
                  hintText: 'Select a date',
                  suffixIcon: Icon(Icons.calendar_today_outlined),
                ),
                validator: (_) => _preferredDate == null
                    ? 'Select an inspection date.'
                    : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _message,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(
                  labelText: 'Message (optional)',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
                Text(_error!, style: const TextStyle(color: Colors.red)),
              ],
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: _submitting ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _submitting
            ? null
            : !_requestSaved
            ? _submit
            : _savedWhatsAppUri == null
            ? null
            : _openWhatsApp,
        child: Text(
          _submitting
              ? 'Sending…'
              : !_requestSaved
              ? 'Continue to WhatsApp'
              : _savedWhatsAppUri == null
              ? 'Request Saved'
              : 'Open WhatsApp',
        ),
      ),
    ],
  );
}

String? _required(String? value) =>
    value == null || value.trim().isEmpty ? 'This field is required.' : null;
