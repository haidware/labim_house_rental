import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:rooms_rental_web/main.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _TestVideoPlayerPlatform extends VideoPlayerPlatform {
  final Map<int, StreamController<VideoEvent>> _streams = {};
  int _nextPlayerId = 0;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final playerId = _nextPlayerId++;
    final events = StreamController<VideoEvent>();
    _streams[playerId] = events;
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 30),
        size: const Size(1920, 1080),
      ),
    );
    return playerId;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _streams[playerId]!.stream;

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Widget buildView(int playerId) => const SizedBox.shrink();

  @override
  Future<void> dispose(int playerId) async {
    final events = _streams.remove(playerId);
    if (events != null) await events.close();
  }

  Future<void> disposeStreams() async {
    for (final stream in _streams.values) {
      await stream.close();
    }
    _streams.clear();
  }
}

void main() {
  test('share links open the exact home or land listing', () {
    final baseUri = Uri.parse('https://rental.naijarooms.com/?source=test');

    expect(
      rentalListingShareUri(
        baseUri: baseUri,
        landProperties: false,
        slug: 'verified-family-home',
      ).toString(),
      'https://rental.naijarooms.com/homes/verified-family-home/',
    );
    expect(
      rentalListingShareUri(
        baseUri: baseUri,
        landProperties: true,
        slug: 'lekki-land',
        proxyPrefix: '/rentals',
      ).toString(),
      'https://rental.naijarooms.com/rentals/land/lekki-land/',
    );
  });

  test(
    'proxy mode prefixes rental API requests with its same-origin path',
    () async {
      final requests = <http.Request>[];
      final api = RentalApi(
        proxyPrefix: '/rentals',
        client: MockClient((request) async {
          requests.add(request);
          return _listingResponse();
        }),
      );

      await api.loadListings();

      expect(requests.single.url.path, '/rentals/api/public/listings/');
    },
  );

  testWidgets(
    'rental homepage matches NaijaRooms categories and displays live data',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: RentalHomePage(api: RentalApi(client: _mockClient())),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('NaijaRooms.'), findsOneWidget);
      expect(find.text('Hotels'), findsOneWidget);
      expect(find.text('Apartment'), findsOneWidget);
      expect(find.text('Homes'), findsOneWidget);
      expect(find.text('Land/Properties'), findsOneWidget);
      expect(find.byIcon(Icons.bed_outlined), findsWidgets);
      expect(find.byIcon(Icons.apartment_outlined), findsWidgets);
      expect(find.byIcon(Icons.home_outlined), findsWidgets);
      expect(find.byIcon(Icons.map_outlined), findsWidgets);
      expect(
        tester.getTopLeft(find.byIcon(Icons.bed_outlined).last).dy,
        tester.getTopLeft(find.byIcon(Icons.home_outlined).last).dy,
      );
      expect(find.text('Find your next home'), findsOneWidget);
      await tester.tap(find.byTooltip('Install NaijaRooms'));
      await tester.pumpAndSettle();
      expect(find.text('Add NaijaRooms to your home screen'), findsOneWidget);
      expect(find.textContaining('Open this page in Safari'), findsOneWidget);
      expect(find.textContaining('Open this page in Chrome'), findsOneWidget);
      await tester.tap(find.text('Got it'));
      await tester.pumpAndSettle();
      final listHomeButton = find.text('List a home for rent');
      expect(listHomeButton, findsOneWidget);
      expect(tester.getTopLeft(listHomeButton).dy, lessThan(844));
      expect(find.text('Own a property?'), findsNothing);
      await tester.scrollUntilVisible(
        find.text('Verified family home'),
        500,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.byType(PageView).first);
      await tester.pumpAndSettle();
      expect(find.text('Verified family home'), findsOneWidget);
      expect(find.text('₦100,000 / approx. month'), findsOneWidget);
      expect(find.byTooltip('Play property video'), findsOneWidget);
      expect(find.byTooltip('Copy share link'), findsOneWidget);
      expect(find.text('1/3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('home listings paginate five at a time', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          api: RentalApi(
            client: MockClient(
              (_) async => _paginatedListingsResponse(landProperties: false),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView).first,
          matching: find.byType(Scrollable),
        )
        .first;

    await tester.scrollUntilVisible(
      find.byTooltip('Next page'),
      500,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('Showing 1–5 of 12 homes'), findsOneWidget);
    expect(find.text('Home listing 6'), findsNothing);

    await tester.scrollUntilVisible(
      find.byTooltip('Next page'),
      500,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Home listing 6'));
    await tester.pumpAndSettle();
    expect(find.text('Home listing 6'), findsOneWidget);
    expect(find.text('Home listing 1'), findsNothing);
    await tester.scrollUntilVisible(
      find.byTooltip('Next page'),
      500,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('Showing 6–10 of 12 homes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rental gallery places video before photos and plays inline', (
    tester,
  ) async {
    final previousPlatform = VideoPlayerPlatform.instance;
    final platform = _TestVideoPlayerPlatform();
    VideoPlayerPlatform.instance = platform;
    addTearDown(() async {
      VideoPlayerPlatform.instance = previousPlatform;
      await platform.disposeStreams();
    });
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(api: RentalApi(client: _mockClient())),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Verified family home'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(find.byType(PageView).first);
    await tester.pumpAndSettle();

    expect(find.text('1/3'), findsOneWidget);
    await tester.drag(find.byType(PageView).first, const Offset(-250, 0));
    await tester.pumpAndSettle();
    expect(find.text('2/3'), findsOneWidget);
    await tester.drag(find.byType(PageView).first, const Offset(250, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Play property video'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Expand video'), findsOneWidget);
    await tester.tap(find.byTooltip('Expand video'));
    await tester.pumpAndSettle();
    expect(find.text('Verified family home'), findsWidgets);
    expect(find.byTooltip('Close full-screen video'), findsOneWidget);
    await tester.tap(find.byTooltip('Close full-screen video'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('land tab shows published property sale listings', (
    tester,
  ) async {
    final listingRequests = <http.Request>[];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          landProperties: true,
          api: RentalApi(
            client: MockClient((request) async {
              listingRequests.add(request);
              return _landListingResponse();
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(listingRequests.single.url.queryParameters['category'], 'land');
    expect(
      listingRequests.single.url.queryParameters['transaction_type'],
      'all',
    );
    expect(find.text('Find land and properties'), findsOneWidget);
    expect(find.text('Own land or property?'), findsOneWidget);
    expect(
      find.text('Apply to list your land or property with NaijaRooms.'),
      findsOneWidget,
    );
    final listPropertyButton = find.text('List land/property');
    expect(listPropertyButton, findsOneWidget);
    expect(tester.getTopLeft(listPropertyButton).dy, lessThan(844));
    expect(find.text('Request land/property account'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Lekki plot'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('₦9,000,000 asking price'), findsOneWidget);
    expect(find.text('Request Inspection'), findsOneWidget);
    expect(find.byTooltip('Copy share link'), findsOneWidget);
    expect(find.byTooltip('Play property video'), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('land/property listings paginate five at a time', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          landProperties: true,
          api: RentalApi(
            client: MockClient(
              (_) async => _paginatedListingsResponse(landProperties: true),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byType(CustomScrollView).first,
          matching: find.byType(Scrollable),
        )
        .first;

    await tester.scrollUntilVisible(
      find.byTooltip('Next page'),
      500,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('Showing 1–5 of 12 properties'), findsOneWidget);
    expect(find.text('Property listing 6'), findsNothing);

    await tester.scrollUntilVisible(
      find.byTooltip('Next page'),
      500,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Next page'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Property listing 6'));
    await tester.pumpAndSettle();
    expect(find.text('Property listing 6'), findsOneWidget);
    expect(find.text('Property listing 1'), findsNothing);
    await tester.scrollUntilVisible(
      find.byTooltip('Next page'),
      500,
      scrollable: scrollable,
    );
    await tester.ensureVisible(find.byTooltip('Next page'));
    await tester.pumpAndSettle();
    expect(find.text('Showing 6–10 of 12 properties'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shared home link opens its listing and copies its URL', (
    tester,
  ) async {
    final requests = <http.Request>[];
    String? copiedText;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText =
            (call.arguments as Map<dynamic, dynamic>)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          initialListingSlug: 'verified-family-home',
          api: RentalApi(
            client: MockClient((request) async {
              requests.add(request);
              if (request.url.path == '/api/public/listings/') {
                return _listingResponse();
              }
              if (request.url.path ==
                  '/api/public/listings/verified-family-home/views/') {
                return http.Response('{}', 200);
              }
              return http.Response('{}', 404);
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Verified family home'), findsOneWidget);
    expect(find.text('A verified home.'), findsOneWidget);
    expect(find.text('Find your next home'), findsNothing);
    await tester.tap(find.byTooltip('Copy share link'));
    await tester.pumpAndSettle();

    expect(Uri.parse(copiedText!).path, '/homes/verified-family-home/');
    expect(find.text('Share link copied to clipboard.'), findsOneWidget);
    final viewRequests = requests
        .where((request) => request.url.path.endsWith('/views/'))
        .toList();
    expect(viewRequests, hasLength(1));
    expect(viewRequests.single.method, 'POST');
    expect(viewRequests.single.headers['X-CSRFToken'], 'csrf-test-token');
    expect(tester.takeException(), isNull);
  });

  testWidgets('shared land link records a property view', (tester) async {
    final requests = <http.Request>[];

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          landProperties: true,
          initialListingSlug: 'lekki-land',
          api: RentalApi(
            client: MockClient((request) async {
              requests.add(request);
              if (request.url.path == '/api/public/listings/') {
                return _landListingResponse();
              }
              if (request.url.path ==
                  '/api/public/listings/lekki-land/views/') {
                return http.Response('{}', 200);
              }
              return http.Response('{}', 404);
            }),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Lekki plot'), findsOneWidget);
    expect(
      requests.where((request) => request.url.path.endsWith('/views/')),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('land owner request opens a prepared admin WhatsApp message', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final whatsappUris = <Uri>[];
    final requestFlow = <String>[];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          landProperties: true,
          api: RentalApi(
            client: MockClient((request) async {
              requests.add(request);
              requestFlow.add('api:${request.url.path}');
              if (request.url.path == '/api/public/listings/') {
                return _landListingResponse();
              }
              if (request.url.path == '/api/public/property-requests/') {
                return http.Response(
                  jsonEncode({
                    'message': 'Your request was saved.',
                    'whatsapp_url':
                        'https://wa.me/2348127499576?text=Property+listing+request',
                  }),
                  201,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('{}', 404);
            }),
            whatsappWindowPreparer: () async {
              requestFlow.add('prepare-whatsapp');
              return true;
            },
            whatsappLauncher: (uri) async {
              requestFlow.add('open-whatsapp');
              whatsappUris.add(uri);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    requestFlow.clear();

    await tester.tap(find.text('List land/property'));
    await tester.pumpAndSettle();
    expect(find.text('List land or property'), findsOneWidget);
    expect(
      find.textContaining('open a prepared WhatsApp message'),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'Land Owner');
    await tester.enterText(find.byType(TextFormField).at(1), '+2348012345678');
    await tester.enterText(
      find.byType(TextFormField).at(2),
      'Plot 12, Lekki, Lagos',
    );
    await tester.drag(
      find.byType(SingleChildScrollView).last,
      const Offset(0, -250),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Send request'));
    await tester.pumpAndSettle();

    final request = requests.last;
    expect(request.url.path, '/api/public/property-requests/');
    expect(jsonDecode(request.body)['property_type'], 'land');
    expect(jsonDecode(request.body)['terms_accepted'], isTrue);
    expect(
      requestFlow.indexOf('prepare-whatsapp'),
      lessThan(requestFlow.indexOf('api:/api/public/property-requests/')),
    );
    expect(
      requestFlow.indexOf('api:/api/public/property-requests/'),
      lessThan(requestFlow.indexOf('open-whatsapp')),
    );
    expect(whatsappUris, hasLength(1));
    expect(whatsappUris.single.host, 'wa.me');
    expect(whatsappUris.single.path, '/2348127499576');
    expect(find.text('Your request was saved.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inspection requests save and open WhatsApp with details', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final whatsappUris = <Uri>[];
    final paystackUris = <Uri>[];
    final requestFlow = <String>[];
    var verificationAttempts = 0;
    const paymentReference = 'NRINS-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          api: RentalApi(
            client: MockClient((request) async {
              requests.add(request);
              requestFlow.add('api:${request.url.path}');
              if (request.url.path == '/api/public/listings/') {
                return _listingResponse();
              }
              if (request.url.path.endsWith(
                '/inspection-payments/initialize/',
              )) {
                requestFlow.add('initialize-payment');
                return http.Response(
                  jsonEncode({
                    'authorization_url':
                        'https://checkout.paystack.com/checkout-token',
                    'reference': paymentReference,
                    'amount_kobo': 500000,
                    'currency': 'NGN',
                  }),
                  201,
                  headers: {'content-type': 'application/json'},
                );
              }
              if (request.url.path.endsWith('/inspection-payments/verify/')) {
                requestFlow.add('verify-payment');
                verificationAttempts++;
                if (verificationAttempts == 1) {
                  return http.Response(
                    jsonEncode({
                      'error':
                          'Paystack has not confirmed this payment yet. Complete checkout, then verify again.',
                    }),
                    402,
                    headers: {'content-type': 'application/json'},
                  );
                }
                return http.Response(
                  jsonEncode({
                    'verified': true,
                    'reference': paymentReference,
                    'email': 'guest@example.com',
                  }),
                  200,
                  headers: {'content-type': 'application/json'},
                );
              }
              if (request.url.path.endsWith('/inspection-requests/')) {
                requestFlow.add('save-inspection');
                return http.Response(
                  jsonEncode({
                    'message':
                        'Your inspection request was saved. Review and send it to the landlord.',
                    'whatsapp_number': '+2348099999999',
                  }),
                  201,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('{}', 404);
            }),
            whatsappWindowPreparer: () async {
              requestFlow.add('prepare-whatsapp');
              return true;
            },
            whatsappLauncher: (uri) async {
              requestFlow.add('open-whatsapp');
              whatsappUris.add(uri);
              return true;
            },
            paystackLauncher: (uri) async {
              requestFlow.add('open-paystack');
              paystackUris.add(uri);
              return true;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    requestFlow.clear();

    await tester.scrollUntilVisible(
      find.text('Request Inspection'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Request Inspection'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining(
        'refundable only if NaijaRooms confirms the property is unavailable while it remains listed',
      ),
      findsOneWidget,
    );
    expect(find.text('Owner / landlord: Property Owner'), findsOneWidget);
    expect(find.text('Full name'), findsNothing);
    await tester.enterText(
      find.byType(TextFormField).first,
      'guest@example.com',
    );
    await tester.tap(find.text('Pay ₦5,000 with Paystack'));
    await tester.pumpAndSettle();
    expect(paystackUris.single.host, 'checkout.paystack.com');
    expect(find.text('Full name'), findsNothing);
    expect(
      requests.where(
        (request) => request.url.path.endsWith('/inspection-requests/'),
      ),
      isEmpty,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('Full name'), findsNothing);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(verificationAttempts, 2);
    expect(find.text('Full name'), findsOneWidget);
    expect(
      find.textContaining('You must tap Send in WhatsApp'),
      findsOneWidget,
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'Guest Example');
    await tester.enterText(find.byType(TextFormField).at(2), '+2348012345678');
    await tester.tap(find.byIcon(Icons.calendar_today_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue to WhatsApp'));
    await tester.pumpAndSettle();

    final submission = requests.last;
    expect(submission.method, 'POST');
    expect(submission.headers['X-CSRFToken'], 'csrf-test-token');
    expect(jsonDecode(submission.body)['guest_name'], 'Guest Example');
    expect(jsonDecode(submission.body)['payment_reference'], paymentReference);
    expect(
      requestFlow.indexOf('initialize-payment'),
      lessThan(requestFlow.indexOf('verify-payment')),
    );
    expect(
      requestFlow.indexOf('verify-payment'),
      lessThan(requestFlow.indexOf('save-inspection')),
    );
    expect(
      jsonDecode(submission.body)['preferred_date'],
      matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')),
    );
    final inspectionRequestIndex = requestFlow.indexWhere(
      (event) =>
          event.startsWith('api:') && event.endsWith('/inspection-requests/'),
    );
    expect(
      requestFlow.indexOf('prepare-whatsapp'),
      lessThan(inspectionRequestIndex),
    );
    expect(
      inspectionRequestIndex,
      lessThan(requestFlow.indexOf('open-whatsapp')),
    );
    expect(whatsappUris, hasLength(1));
    expect(whatsappUris.single.host, 'wa.me');
    expect(whatsappUris.single.path, '/2348099999999');
    expect(
      whatsappUris.single.queryParameters['text'],
      contains('Property: Verified family home'),
    );
    expect(
      whatsappUris.single.queryParameters['text'],
      contains('Owner / landlord: Property Owner'),
    );
    expect(
      whatsappUris.single.queryParameters['text'],
      contains('Preferred inspection date:'),
    );
    expect(
      whatsappUris.single.queryParameters['text'],
      contains('Customer email: guest@example.com'),
    );
    expect(
      whatsappUris.single.queryParameters['text'],
      isNot(contains('https://')),
    );
    expect(find.textContaining('inspection request was saved'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Paystack callback returns to the inspection form automatically',
    (tester) async {
      var verificationAttempts = 0;
      final requests = <http.Request>[];
      const paymentReference = 'NRINS-cccccccccccccccccccccccccccccccc';
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          home: RentalHomePage(
            initialListingSlug: 'verified-family-home',
            initialPaymentReference: paymentReference,
            api: RentalApi(
              client: MockClient((request) async {
                requests.add(request);
                if (request.url.path == '/api/public/listings/') {
                  return _listingResponse();
                }
                if (request.url.path.endsWith('/views/')) {
                  return http.Response('{}', 200);
                }
                if (request.url.path.endsWith('/inspection-payments/verify/')) {
                  verificationAttempts++;
                  if (verificationAttempts == 1) {
                    expect(
                      jsonDecode(request.body).containsKey('email'),
                      isFalse,
                    );
                    return http.Response(
                      jsonEncode({'error': 'Payment is still processing.'}),
                      402,
                      headers: {'content-type': 'application/json'},
                    );
                  }
                  return http.Response(
                    jsonEncode({
                      'verified': true,
                      'reference': paymentReference,
                      'email': 'guest@example.com',
                    }),
                    200,
                    headers: {'content-type': 'application/json'},
                  );
                }
                return http.Response('{}', 404);
              }),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(verificationAttempts, 1);
      expect(find.textContaining('Confirming your payment'), findsOneWidget);
      expect(find.text('Email address'), findsNothing);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      expect(verificationAttempts, 2);
      expect(find.text('Full name'), findsOneWidget);
      expect(find.text('Pay inspection request fee'), findsNothing);
      expect(
        requests.where(
          (request) => request.url.path.endsWith('/inspection-requests/'),
        ),
        isEmpty,
      );
    },
  );

  testWidgets('unverified inspection payment keeps the request form locked', (
    tester,
  ) async {
    final requests = <http.Request>[];
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: RentalHomePage(
          landProperties: true,
          api: RentalApi(
            client: MockClient((request) async {
              requests.add(request);
              if (request.url.path == '/api/public/listings/') {
                return _landListingResponse();
              }
              if (request.url.path.endsWith(
                '/inspection-payments/initialize/',
              )) {
                return http.Response(
                  jsonEncode({
                    'authorization_url':
                        'https://checkout.paystack.com/checkout-token',
                    'reference': 'NRINS-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
                  }),
                  201,
                  headers: {'content-type': 'application/json'},
                );
              }
              if (request.url.path.endsWith('/inspection-payments/verify/')) {
                return http.Response(
                  jsonEncode({
                    'error':
                        'Paystack has not confirmed this payment yet. Complete checkout, then verify again.',
                  }),
                  402,
                  headers: {'content-type': 'application/json'},
                );
              }
              return http.Response('{}', 404);
            }),
            paystackLauncher: (_) async => true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('Request Inspection'),
      500,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Request Inspection'));
    await tester.tap(find.text('Request Inspection'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextFormField).first,
      'guest@example.com',
    );
    await tester.tap(find.text('Pay ₦5,000 with Paystack'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Waiting for Paystack to confirm'),
      findsOneWidget,
    );
    expect(find.text('Full name'), findsNothing);
    expect(
      requests.where(
        (request) => request.url.path.endsWith('/inspection-requests/'),
      ),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });
}

MockClient _mockClient() => MockClient((request) async {
  if (request.url.path == '/api/public/listings/') return _listingResponse();
  return http.Response('{}', 404);
});

http.Response _listingResponse() => http.Response(
  jsonEncode({
    'csrf_token': 'csrf-test-token',
    'cities': ['Lagos'],
    'listing_count': 1,
    'listings': [
      {
        'id': 'listing-1',
        'slug': 'verified-family-home',
        'title': 'Verified family home',
        'owner_name': 'Property Owner',
        'description': 'A verified home.',
        'address': '12 Test Street',
        'city': 'Lagos',
        'state': 'Lagos',
        'property_type': 'House',
        'bedrooms': 3,
        'bathrooms': 2,
        'annual_rent': 1200000,
        'monthly_rent': 100000,
        'video_url': 'https://storage.example/house.mp4',
        'photos': [
          {'image': 'https://storage.example/house-front.jpg'},
          {'image': 'https://storage.example/house-kitchen.jpg'},
        ],
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _landListingResponse() => http.Response(
  jsonEncode({
    'csrf_token': 'csrf-test-token',
    'cities': ['Lagos'],
    'listing_count': 1,
    'listings': [
      {
        'id': 'land-1',
        'slug': 'lekki-land',
        'title': 'Lekki plot',
        'owner_name': 'Landlord Name',
        'description': 'Verified residential land.',
        'address': 'Lekki Phase 1',
        'city': 'Lagos',
        'state': 'Lagos',
        'category': 'land',
        'transaction_type': 'sale',
        'property_type': 'Residential land',
        'bedrooms': 0,
        'bathrooms': 0,
        'annual_rent': 0,
        'sale_price': 9000000,
        'video_url': 'https://storage.example/land.mp4',
        'photos': [
          {'image': 'https://storage.example/land-boundary.jpg'},
        ],
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json'},
);

http.Response _paginatedListingsResponse({required bool landProperties}) =>
    http.Response(
      jsonEncode({
        'csrf_token': 'csrf-test-token',
        'cities': ['Lagos'],
        'listing_count': 12,
        'listings': [
          for (var index = 1; index <= 12; index++)
            {
              'id': '${landProperties ? 'land' : 'home'}-$index',
              'slug': 'listing-$index',
              'title': '${landProperties ? 'Property' : 'Home'} listing $index',
              'description': 'A verified listing.',
              'address': '$index Test Street',
              'city': 'Lagos',
              'state': 'Lagos',
              'category': landProperties ? 'land' : 'home',
              'transaction_type': landProperties ? 'sale' : 'rent',
              'property_type': landProperties ? 'Residential land' : 'House',
              'bedrooms': landProperties ? 0 : 3,
              'bathrooms': landProperties ? 0 : 2,
              'annual_rent': landProperties ? 0 : 1200000,
              'monthly_rent': landProperties ? 0 : 100000,
              'sale_price': landProperties ? 9000000 : 0,
              'photos': <Map<String, dynamic>>[],
            },
        ],
      }),
      200,
      headers: {'content-type': 'application/json'},
    );
