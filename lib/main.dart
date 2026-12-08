import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:convert';
import 'dart:async';

import 'package:geolocator/geolocator.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:firebase_core/firebase_core.dart';

import 'firebase_options.dart';
import 'station_data.dart';

bool _isSharedMediaLink(String value) {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == 'photos.app.goo.gl' ||
      host == 'photos.google.com' ||
      host == 'www.facebook.com' ||
      host == 'facebook.com' ||
      host == 'm.facebook.com';
}

Future<void> _openSharedMediaLink(String value) async {
  final uri = Uri.tryParse(value.trim());
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) return;
  try {
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('Shared media link error: $e');
  }
}

final ValueNotifier<Locale> appLocale = ValueNotifier<Locale>(
  const Locale('ar'),
);

Future<void> changeAppLanguage(String languageCode) async {
  final code = languageCode == 'en' ? 'en' : 'ar';
  // Apply immediately so the UI never depends on storage completing.
  appLocale.value = Locale(code);
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('app_language', code);
  } catch (_) {
    // Keep the selected language for this session if storage is unavailable.
  }
}

abstract class LocaleAwareState<T extends StatefulWidget> extends State<T> {
  @override
  void initState() {
    super.initState();
    appLocale.addListener(_onLocaleChanged);
  }

  void _onLocaleChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    appLocale.removeListener(_onLocaleChanged);
    super.dispose();
  }
}

Widget languageSwitch() {
  return ValueListenableBuilder<Locale>(
    valueListenable: appLocale,
    builder: (context, locale, child) {
      return TextButton(
        onPressed: () {
          changeAppLanguage(locale.languageCode == 'ar' ? 'en' : 'ar');
        },
        child: Text(
          locale.languageCode == 'ar' ? 'English' : 'العربية',
          style: TextStyle(
            color: IconTheme.of(context).color ??
                Theme.of(context).colorScheme.onSurface,
            fontWeight: FontWeight.bold,
          ),
        ),
      );
    },
  );
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.android);

  final prefs = await SharedPreferences.getInstance();
  final savedLanguage = prefs.getString('app_language') ?? 'ar';
  appLocale.value = Locale(savedLanguage == 'en' ? 'en' : 'ar');

  runApp(const GoldenLouageApp());
}

class GoldenLouageApp extends StatelessWidget {
  const GoldenLouageApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Locale>(
      valueListenable: appLocale,
      builder: (context, locale, child) {
        return MaterialApp(
          debugShowCheckedModeBanner: false,
          title: 'Golden Louage',
          locale: locale,
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFFDAA520),
            ),
            fontFamily: 'Roboto',
          ),
          home: const MainEntryScreen(),
        );
      },
    );
  }
}

class PassengerHome extends StatefulWidget {
  const PassengerHome({super.key});

  @override
  State<PassengerHome> createState() => _PassengerHomeState();
}

class _PassengerHomeState extends LocaleAwareState<PassengerHome> {
  List<StationOption> stations = [];
  String? originId;
  String? destinationId;
  bool stationsLoading = true;

  @override
  void initState() {
    super.initState();
    loadStations();
  }

  Future<void> loadStations() async {
    try {
      final loaded = await StationData.load();
      if (!mounted) return;
      setState(() {
        stations = loaded;
        stationsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => stationsLoading = false);
      showMessage(
        appLocale.value.languageCode == 'en'
            ? 'Could not load stations.'
            : 'تعذر تحميل قائمة المحطات.',
      );
    }
  }

  StationOption? findStation(String? id) {
    for (final station in stations) {
      if (station.id == id) return station;
    }
    return null;
  }

  Future<void> searchTrips() async {
    final selectedOrigin = findStation(originId);
    final selectedDestination = findStation(destinationId);

    if (selectedOrigin == null || selectedDestination == null) {
      showMessage(
        appLocale.value.languageCode == 'en'
            ? 'Please select origin and destination.'
            : 'يرجى اختيار محطة الانطلاق والوصول',
      );
      return;
    }

    if (selectedOrigin.id == selectedDestination.id) {
      showMessage(
        appLocale.value.languageCode == 'en'
            ? 'Origin and destination must be different.'
            : 'محطة الانطلاق والوصول لا يمكن أن تكونا متطابقتين',
      );
      return;
    }

    final auth = FirebaseAuth.instance;

    if (auth.currentUser == null) {
      final loggedIn = await Navigator.push<bool>(
        context,
        MaterialPageRoute(
          builder: (_) => const AccountScreen(createAccount: false),
        ),
      );

      if (!mounted || loggedIn != true) return;
    }

    try {
      final user = auth.currentUser;
      if (user == null) {
        showMessage(
          appLocale.value.languageCode == 'en'
              ? 'Please log in first.'
              : 'يرجى تسجيل الدخول أولاً',
        );
        return;
      }

      final token = await user.getIdToken(true);
      final response = await http.get(
        Uri.parse(
          'https://golden-louage-api-v542.dkhilislimhedi.workers.dev/passengers/me',
        ),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 25));

      final data = jsonDecode(response.body);

      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          data is! Map ||
          data['success'] != true ||
          data['passenger'] is! Map ||
          data['passenger']['role'] != 'passenger') {
        showMessage(
          data is Map
              ? data['error']?.toString() ??
                  (appLocale.value.languageCode == 'en'
                      ? 'Passenger verification failed.'
                      : 'تعذر التحقق من حساب المسافر')
              : (appLocale.value.languageCode == 'en'
                  ? 'Invalid server response.'
                  : 'استجابة غير صالحة من الخادم'),
        );
        return;
      }

      if (!mounted) return;

      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => SearchResultsScreen(
            origin: selectedOrigin.value,
            destination: selectedDestination.value,
          ),
        ),
      );
    } catch (e) {
      if (mounted) {
        showMessage(
          appLocale.value.languageCode == 'en'
              ? 'Account verification failed: $e'
              : 'تعذر التحقق من الحساب: $e',
        );
      }
    }
  }

  void _openMyBookings() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const PassengerBookingsScreen()),
    );
  }

  void showMessage(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final en = appLocale.value.languageCode == 'en';
    return Directionality(
      textDirection: en ? TextDirection.ltr : TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFFF5F5F5),
        appBar: AppBar(
          backgroundColor: const Color(0xFF173B32),
          foregroundColor: Colors.white,
          title: const Text(
            'Golden Louage',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          centerTitle: true,
          actions: [
            IconButton(
              tooltip: en ? 'My bookings' : 'حجوزاتي',
              icon: const Icon(Icons.confirmation_number_outlined),
              onPressed: _openMyBookings,
            ),
            languageSwitch(),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            const SizedBox(height: 15),
            const Icon(Icons.local_taxi, size: 75, color: Color(0xFFDAA520)),
            const SizedBox(height: 10),
            Text(
              en ? 'Your journey starts here' : 'رحلتك تبدأ من هنا',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 25,
                fontWeight: FontWeight.bold,
                color: Color(0xFF173B32),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              en
                  ? 'Find available louages and book your seat without a long wait'
                  : 'اعرف اللواج المتاحة واحجز مقعدك دون انتظار طويل',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 15, color: Colors.black54),
            ),
            const SizedBox(height: 18),
            const ActiveAdsBanner(),
            const SizedBox(height: 24),
            Card(
              elevation: 2,
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      en ? 'Find your trip' : 'ابحث عن رحلتك',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 20),
                    if (stationsLoading)
                      const Center(child: CircularProgressIndicator())
                    else if (stations.isEmpty)
                      Text(
                        en
                            ? 'No stations currently available'
                            : 'لا توجد محطات متاحة حالياً',
                      ),
                    if (!stationsLoading && stations.isNotEmpty) ...[
                      DropdownButtonFormField<String>(
                        initialValue: originId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: en ? 'Origin' : 'محطة الانطلاق',
                          prefixIcon: Icon(Icons.trip_origin),
                          border: OutlineInputBorder(),
                        ),
                        items: stations.map((station) {
                          return DropdownMenuItem<String>(
                            value: station.id,
                            child: Text(
                              station.label(appLocale.value.languageCode),
                            ),
                          );
                        }).toList(),
                        onChanged: (value) {
                          setState(() => originId = value);
                        },
                      ),
                      const SizedBox(height: 18),
                      DropdownButtonFormField<String>(
                        initialValue: destinationId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: en ? 'Destination' : 'محطة الوصول',
                          prefixIcon: Icon(Icons.location_on),
                          border: OutlineInputBorder(),
                        ),
                        items: stations.map((station) {
                          return DropdownMenuItem<String>(
                            value: station.id,
                            child: Text(
                              station.label(appLocale.value.languageCode),
                            ),
                          );
                        }).toList(),
                        onChanged: (value) {
                          setState(() => destinationId = value);
                        },
                      ),
                    ],
                    const SizedBox(height: 22),
                    SizedBox(
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: searchTrips,
                        icon: const Icon(Icons.search),
                        label: Text(
                          en ? 'Search louages' : 'البحث عن اللواج',
                          style: TextStyle(fontSize: 17),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF173B32),
                          foregroundColor: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 25),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      en ? 'Passenger account' : 'حساب المسافر',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    ElevatedButton(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                const AccountScreen(createAccount: true),
                          ),
                        );
                      },
                      child: Text(
                        en
                            ? 'Log in or create an account'
                            : 'الدخول أو إنشاء حساب',
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'Golden Louage',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.black45,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class PassengerBookingsScreen extends StatefulWidget {
  const PassengerBookingsScreen({super.key});

  @override
  State<PassengerBookingsScreen> createState() =>
      _PassengerBookingsScreenState();
}

class _PassengerBookingsScreenState
    extends LocaleAwareState<PassengerBookingsScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  List<dynamic> _bookings = [];
  bool _loading = true;
  String _message = '';
  Timer? _timer;
  Timer? _holdTimer;
  String? _trackingTripId;
  String _locationText = '';

  final Set<String> _confirmingBookings = {};
  final Map<String, String> _driverPhones = {};

  bool get _isArabic => appLocale.value.languageCode != 'en';

  String _bookingId(Map<String, dynamic> booking) {
    return (booking['id'] ??
            booking['bookingId'] ??
            booking['documentId'] ??
            '')
        .toString();
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final token = await FirebaseAuth.instance.currentUser?.getIdToken();
    if (token == null) {
      throw Exception(
        _isArabic ? 'يلزم تسجيل الدخول' : 'Please sign in first.',
      );
    }

    final uri = Uri.parse('$_apiUrl$path');
    final headers = {
      'Authorization': 'Bearer $token',
      if (body != null) 'Content-Type': 'application/json',
    };

    final response = method == 'GET'
        ? await http.get(uri, headers: headers)
        : await http.post(
            uri,
            headers: headers,
            body: body == null ? null : jsonEncode(body),
          );

    final data = jsonDecode(response.body) as Map<String, dynamic>;

    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        data['success'] != true) {
      throw Exception(
        data['error'] ??
            (_isArabic
                ? 'تعذر تنفيذ الطلب'
                : 'The request could not be completed.'),
      );
    }
    return data;
  }

  @override
  void initState() {
    super.initState();
    _loadBookings();

    _holdTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && _bookings.any((b) => b is Map && b['status'] == 'held')) {
        setState(() {});
      }
    });
  }

  Future<void> _loadBookings() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _message = '';
    });

    try {
      final data = await _request('GET', '/bookings/mine');
      if (!mounted) return;

      final bookings = (data['bookings'] as List?) ?? [];
      setState(() {
        _bookings = bookings;
        _loading = false;
      });

      for (final item in bookings) {
        if (item is! Map) continue;
        final booking = Map<String, dynamic>.from(item);
        final status = booking['status']?.toString() ?? '';
        final tripId = booking['tripId']?.toString() ?? '';

        if (tripId.isNotEmpty &&
            ['pending', 'held', 'confirmed'].contains(status) &&
            !_driverPhones.containsKey(tripId)) {
          _loadDriverPhone(tripId);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _message = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _loadDriverPhone(String tripId) async {
    try {
      final data = await _request(
        'GET',
        '/trips/${Uri.encodeComponent(tripId)}',
      );
      final trip = data['trip'];
      final phone = trip is Map ? (trip['driverPhone'] ?? '').toString() : '';

      if (mounted && phone.isNotEmpty) {
        setState(() => _driverPhones[tripId] = phone);
      }
    } catch (_) {
      // قد لا تسمح حالة الحجز بعرض تفاصيل الرحلة.
    }
  }

  Future<void> _confirmBooking(Map<String, dynamic> booking) async {
    final id = _bookingId(booking);
    if (id.isEmpty || _confirmingBookings.contains(id)) return;

    setState(() => _confirmingBookings.add(id));

    try {
      await _request('POST', '/bookings/${Uri.encodeComponent(id)}/confirm');

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _isArabic
                ? 'تم تأكيد الحجز بنجاح'
                : 'Booking confirmed successfully',
          ),
        ),
      );
      await _loadBookings();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.toString())));
      await _loadBookings();
    } finally {
      if (mounted) {
        setState(() => _confirmingBookings.remove(id));
      }
    }
  }

  Future<void> _loadLocation(String tripId) async {
    try {
      final data = await _request(
        'GET',
        '/trips/${Uri.encodeComponent(tripId)}/location',
      );
      if (!mounted || _trackingTripId != tripId) return;

      final location = data['location'];
      if (data['isLive'] == true && location is Map) {
        setState(() {
          _locationText = 'خط العرض: ${location['latitude']}\n'
              'خط الطول: ${location['longitude']}';
        });
      } else {
        setState(() {
          _locationText = _isArabic
              ? 'موقع السائق غير متاح حالياً'
              : 'Driver location is currently unavailable';
        });
      }
    } catch (_) {
      if (mounted && _trackingTripId == tripId) {
        setState(() {
          _locationText = _isArabic
              ? 'موقع السائق غير متاح حالياً'
              : 'Driver location is currently unavailable';
        });
      }
    }
  }

  void _track(String tripId) {
    _timer?.cancel();
    setState(() {
      _trackingTripId = tripId;
      _locationText =
          _isArabic ? 'جارٍ جلب موقع السائق...' : 'Loading driver location...';
    });

    _loadLocation(tripId);
    _timer = Timer.periodic(
      const Duration(seconds: 20),
      (_) => _loadLocation(tripId),
    );
  }

  String _statusText(String status) {
    if (!_isArabic) {
      switch (status) {
        case 'pending':
          return 'Waiting for driver';
        case 'held':
          return 'Waiting for your confirmation';
        case 'confirmed':
          return 'Confirmed';
        case 'rejected':
          return 'Rejected';
        case 'cancelled':
          return 'Cancelled';
        case 'expired':
          return 'Expired';
        default:
          return status;
      }
    }

    switch (status) {
      case 'pending':
        return 'في انتظار موافقة السائق';
      case 'held':
        return 'في انتظار تأكيدك';
      case 'confirmed':
        return 'مؤكد';
      case 'rejected':
        return 'مرفوض';
      case 'cancelled':
        return 'ملغى';
      case 'expired':
        return 'انتهت المهلة';
      default:
        return status;
    }
  }

  String _countdown(Duration remaining) {
    final seconds = remaining.inSeconds;
    final minutes = seconds ~/ 60;
    final rest = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:'
        '${rest.toString().padLeft(2, '0')}';
  }

  @override
  void dispose() {
    _timer?.cancel();
    _holdTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isArabic = _isArabic;

    return Scaffold(
      appBar: AppBar(
        title: Text(isArabic ? 'حجوزاتي' : 'My bookings'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: _loadBookings),
          languageSwitch(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _message.isNotEmpty
              ? Center(child: Text(_message))
              : _bookings.isEmpty
                  ? Center(
                      child: Text(isArabic ? 'لا توجد حجوزات' : 'No bookings'))
                  : ListView.builder(
                      padding: const EdgeInsets.all(12),
                      itemCount: _bookings.length,
                      itemBuilder: (context, index) {
                        final booking = Map<String, dynamic>.from(
                          _bookings[index] as Map,
                        );

                        final status = booking['status']?.toString() ?? '';
                        final tripId = booking['tripId']?.toString() ?? '';
                        final id = _bookingId(booking);
                        final expiresAt = DateTime.tryParse(
                          booking['holdExpiresAt']?.toString() ?? '',
                        );
                        final remaining = expiresAt == null
                            ? Duration.zero
                            : expiresAt.difference(DateTime.now());
                        final canConfirm = status == 'held' &&
                            expiresAt != null &&
                            remaining > Duration.zero &&
                            id.isNotEmpty;
                        final confirming = _confirmingBookings.contains(id);
                        final phone = _driverPhones[tripId] ?? '';

                        return Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${booking['origin'] ?? ''} ← '
                                  '${booking['destination'] ?? ''}',
                                  style: const TextStyle(
                                      fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  isArabic
                                      ? 'حالة الحجز: ${_statusText(status)}'
                                      : 'Booking status: ${_statusText(status)}',
                                ),
                                Text(
                                  isArabic
                                      ? 'رقم السيارة: ${booking['vehicleRegistration'] ?? 'غير متوفر'}'
                                      : 'Vehicle: ${booking['vehicleRegistration'] ?? 'Unavailable'}',
                                ),
                                if (phone.isNotEmpty)
                                  SelectableText(
                                    isArabic
                                        ? 'هاتف السائق: $phone'
                                        : 'Driver phone: $phone',
                                  ),
                                if (status == 'held') ...[
                                  const SizedBox(height: 8),
                                  if (expiresAt == null)
                                    Text(
                                      isArabic
                                          ? 'تعذر تحديد وقت انتهاء المهلة. حدّث القائمة.'
                                          : 'Expiry time unavailable. Refresh the list.',
                                    )
                                  else if (remaining > Duration.zero) ...[
                                    Text(
                                      isArabic
                                          ? 'الوقت المتبقي للتأكيد: ${_countdown(remaining)}'
                                          : 'Time left to confirm: ${_countdown(remaining)}',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    const SizedBox(height: 6),
                                    SizedBox(
                                      width: double.infinity,
                                      child: ElevatedButton(
                                        onPressed: confirming || !canConfirm
                                            ? null
                                            : () => _confirmBooking(booking),
                                        child: confirming
                                            ? const SizedBox(
                                                width: 20,
                                                height: 20,
                                                child:
                                                    CircularProgressIndicator(
                                                  strokeWidth: 2,
                                                ),
                                              )
                                            : Text(
                                                isArabic
                                                    ? 'تأكيد الحجز'
                                                    : 'Confirm booking',
                                              ),
                                      ),
                                    ),
                                  ] else
                                    Text(
                                      isArabic
                                          ? 'انتهت مهلة التأكيد. حدّث القائمة.'
                                          : 'Confirmation time expired. Refresh the list.',
                                    ),
                                ],
                                if (status == 'confirmed' && tripId.isNotEmpty)
                                  TextButton.icon(
                                    onPressed: () => _track(tripId),
                                    icon: const Icon(Icons.location_on),
                                    label: Text(
                                      isArabic
                                          ? 'متابعة موقع السائق'
                                          : 'Track driver',
                                    ),
                                  ),
                                if (_trackingTripId == tripId &&
                                    _locationText.isNotEmpty)
                                  Text(_locationText),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
    );
  }
}

class SearchResultsScreen extends StatefulWidget {
  final String origin;
  final String destination;

  const SearchResultsScreen({
    super.key,
    required this.origin,
    required this.destination,
  });

  @override
  State<SearchResultsScreen> createState() => _SearchResultsScreenState();
}

class _SearchResultsScreenState extends LocaleAwareState<SearchResultsScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _trips = [];
  final Set<String> _bookingTrips = {};

  bool get _en => appLocale.value.languageCode == 'en';

  @override
  void initState() {
    super.initState();
    _loadTrips();
  }

  Future<void> _loadTrips() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }

    try {
      final user = FirebaseAuth.instance.currentUser;

      if (user == null) {
        throw Exception(
          _en ? 'Please log in first.' : 'يرجى تسجيل الدخول أولاً.',
        );
      }

      final token = await user.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw Exception(
          _en
              ? 'Could not obtain login token.'
              : 'تعذر الحصول على رمز تسجيل الدخول.',
        );
      }

      final uri = Uri.parse('$_apiUrl/trips').replace(
        queryParameters: {
          'origin': widget.origin,
          'destination': widget.destination,
        },
      );

      final response = await http.get(uri, headers: {
        'Authorization': 'Bearer $token'
      }).timeout(const Duration(seconds: 30));

      final data = jsonDecode(response.body);

      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          data is! Map ||
          data['success'] != true ||
          data['trips'] is! List) {
        throw Exception(
          data is Map
              ? data['error']?.toString() ??
                  (_en ? 'Could not load trips.' : 'تعذر تحميل الرحلات.')
              : (_en
                  ? 'Invalid server response.'
                  : 'استجابة غير صالحة من الخادم.'),
        );
      }

      final trips = (data['trips'] as List)
          .whereType<Map>()
          .map((trip) => Map<String, dynamic>.from(trip))
          .toList();

      if (!mounted) return;

      setState(() {
        _trips = trips;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;

      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _bookSeat(Map<String, dynamic> trip, int seatNumber) async {
    final tripId = (trip['id'] ?? trip['tripId'] ?? trip['documentId'] ?? '')
        .toString()
        .trim();
    if (tripId.isEmpty || _bookingTrips.contains(tripId)) return;

    setState(() => _bookingTrips.add(tripId));
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        throw Exception(_en ? 'Please sign in first.' : 'يرجى تسجيل الدخول');
      }

      final token = await user.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw Exception(
          _en
              ? 'Could not obtain the login token.'
              : 'تعذر الحصول على رمز الدخول',
        );
      }

      final response = await http
          .post(
            Uri.parse('$_apiUrl/bookings'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({'tripId': tripId, 'seatNumber': seatNumber}),
          )
          .timeout(const Duration(seconds: 30));

      final data = jsonDecode(response.body);
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          data is! Map ||
          data['success'] != true) {
        throw Exception(
          data is Map
              ? data['error'] ??
                  (_en ? 'Could not create the booking.' : 'تعذر إنشاء الحجز')
              : (_en ? 'Invalid server response.' : 'استجابة غير صالحة'),
        );
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _en
                ? 'Booking request sent. Waiting for driver approval.'
                : 'تم إرسال طلب الحجز. انتظر موافقة السائق.',
          ),
        ),
      );
      await _loadTrips();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
        );
      }
    } finally {
      if (mounted) setState(() => _bookingTrips.remove(tripId));
    }
  }

  String _field(Map<String, dynamic> trip, String key) {
    final value = trip[key]?.toString().trim();
    return value == null || value.isEmpty ? '-' : value;
  }

  List<int> _seatNumbers(dynamic value) {
    if (value is! List) return [];

    final numbers = value
        .map((item) => int.tryParse(item.toString()))
        .whereType<int>()
        .toList();

    numbers.sort();
    return numbers;
  }

  String _departureLabel(String value) {
    final date = DateTime.tryParse(value);
    if (date == null) return value;

    final local = date.toLocal();
    final day = local.day.toString().padLeft(2, '0');
    final month = local.month.toString().padLeft(2, '0');
    final year = local.year.toString();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');

    return '$day/$month/$year  $hour:$minute';
  }

  Widget _tripCard(Map<String, dynamic> trip) {
    final available = _seatNumbers(trip['availableSeatNumbers']);
    final registration = _field(trip, 'vehicleRegistration');
    final vehicleType = _field(trip, 'vehicleType');
    final driverName = _field(trip, 'driverName');
    final departure = _field(trip, 'departureAt');
    final tripId = (trip['id'] ?? trip['tripId'] ?? trip['documentId'] ?? '')
        .toString()
        .trim();

    return Card(
      margin: const EdgeInsets.only(bottom: 14),
      elevation: 2,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.route, color: Color(0xFFDAA520), size: 27),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '${_field(trip, 'origin')} ← ${_field(trip, 'destination')}',
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                      color: Color(0xFF173B32),
                    ),
                  ),
                ),
              ],
            ),
            const Divider(height: 24),
            _detailRow(
              Icons.access_time,
              _en ? 'Departure' : 'موعد الانطلاق',
              _departureLabel(departure),
            ),
            _detailRow(Icons.person, _en ? 'Driver' : 'السائق', driverName),
            _detailRow(
              Icons.directions_car,
              _en ? 'Vehicle' : 'نوع السيارة',
              vehicleType,
            ),
            _detailRow(
              Icons.confirmation_number,
              _en ? 'Registration number' : 'رقم التسجيل',
              registration,
            ),
            const Divider(height: 24),
            Row(
              children: [
                const Icon(Icons.event_seat, color: Color(0xFF173B32)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _en
                        ? '${available.length} seats available'
                        : '${available.length} مقاعد متاحة',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            if (available.isNotEmpty) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: available.map((number) {
                  return ActionChip(
                    label: Text(number.toString()),
                    backgroundColor: const Color(0xFFE8F1EC),
                    onPressed: tripId.isEmpty || _bookingTrips.contains(tripId)
                        ? null
                        : () => _bookSeat(trip, number),
                  );
                }).toList(),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _detailRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, size: 19, color: Colors.grey.shade700),
          const SizedBox(width: 9),
          Text('$label: '),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: _en ? TextDirection.ltr : TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: Text(_en ? 'Trip results' : 'نتائج البحث'),
          backgroundColor: const Color(0xFF173B32),
          foregroundColor: Colors.white,
          actions: [languageSwitch()],
        ),
        body: RefreshIndicator(
          onRefresh: _loadTrips,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                '${widget.origin} ← ${widget.destination}',
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF173B32),
                ),
              ),
              const SizedBox(height: 20),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(45),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_error != null) ...[
                const Icon(Icons.error_outline, size: 55, color: Colors.red),
                const SizedBox(height: 12),
                Text(_error!, textAlign: TextAlign.center),
                const SizedBox(height: 15),
                Center(
                  child: ElevatedButton.icon(
                    onPressed: _loadTrips,
                    icon: const Icon(Icons.refresh),
                    label: Text(_en ? 'Retry' : 'إعادة المحاولة'),
                  ),
                ),
              ] else if (_trips.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(35),
                  child: Column(
                    children: [
                      const Icon(
                        Icons.search_off,
                        size: 60,
                        color: Colors.grey,
                      ),
                      const SizedBox(height: 15),
                      Text(
                        _en
                            ? 'No available trips for this route.'
                            : 'لا توجد رحلات متاحة لهذا المسار حالياً.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 17),
                      ),
                    ],
                  ),
                )
              else ...[
                Text(
                  _en
                      ? '${_trips.length} available trips'
                      : 'عدد الرحلات المتاحة: ${_trips.length}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                ..._trips.map(_tripCard),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class AccountScreen extends StatefulWidget {
  final bool createAccount;

  const AccountScreen({super.key, required this.createAccount});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends LocaleAwareState<AccountScreen> {
  static const String apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  late bool _loginMode;
  bool _busy = false;
  String? _message;
  bool _success = false;

  @override
  void initState() {
    super.initState();
    _loginMode = !widget.createAccount;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _busy = true;
      _message = null;
    });

    final en = appLocale.value.languageCode == 'en';

    try {
      final auth = FirebaseAuth.instance;

      if (_loginMode) {
        final credential = await auth.signInWithEmailAndPassword(
          email: _emailController.text.trim(),
          password: _passwordController.text,
        );

        final user = credential.user!;
        final token = await user.getIdToken(true);

        final response = await http.get(
          Uri.parse('$apiUrl/passengers/me'),
          headers: {'Authorization': 'Bearer $token'},
        ).timeout(const Duration(seconds: 25));

        final data = jsonDecode(response.body);

        if (response.statusCode < 200 ||
            response.statusCode >= 300 ||
            data is! Map ||
            data['success'] != true ||
            data['passenger'] is! Map ||
            data['passenger']['role'] != 'passenger') {
          throw Exception(
            data is Map
                ? data['error'] ??
                    (en
                        ? 'Passenger profile verification failed.'
                        : 'تعذر التحقق من ملف الراكب.')
                : (en
                    ? 'Invalid server response.'
                    : 'استجابة غير صالحة من الخادم.'),
          );
        }
      } else {
        final email = _emailController.text.trim().toLowerCase();
        final currentUser = auth.currentUser;

        User user;
        if (currentUser != null) {
          if (currentUser.email?.toLowerCase() != email) {
            throw Exception(
              en
                  ? 'Another account is signed in. Please sign out first.'
                  : 'يوجد حساب آخر مفتوح. سجّل الخروج منه أولاً.',
            );
          }
          user = currentUser;
        } else {
          final credential = await auth.createUserWithEmailAndPassword(
            email: email,
            password: _passwordController.text,
          );
          user = credential.user!;
        }

        final token = await user.getIdToken(true);

        final response = await http
            .post(
              Uri.parse('$apiUrl/passengers/profile'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode({
                'fullName': _nameController.text.trim(),
                'phone': _phoneController.text.trim(),
              }),
            )
            .timeout(const Duration(seconds: 25));

        final data = jsonDecode(response.body);

        if (response.statusCode < 200 ||
            response.statusCode >= 300 ||
            data['success'] != true) {
          throw Exception(
            data['error'] ??
                (en
                    ? 'Could not create the passenger profile on the server.'
                    : 'تعذر إنشاء ملف الراكب في الخادم'),
          );
        }
      }

      if (!mounted) return;
      setState(() {
        _success = true;
        _message = _loginMode
            ? (en ? 'Login successful.' : 'تم تسجيل الدخول بنجاح.')
            : (en
                ? 'Account and passenger profile created successfully.'
                : 'تم إنشاء الحساب وملف الراكب بنجاح.');
      });

      if (_loginMode) {
        Navigator.pop(context, true);
      }
    } on FirebaseAuthException catch (e) {
      String message;

      switch (e.code) {
        case 'email-already-in-use':
          message = en
              ? 'This email address is already registered.'
              : 'هذا البريد الإلكتروني مسجل من قبل.';
          break;
        case 'invalid-email':
          message = en
              ? 'The email address is invalid.'
              : 'البريد الإلكتروني غير صحيح.';
          break;
        case 'weak-password':
          message = en
              ? 'Password is too weak. Use at least 6 characters.'
              : 'كلمة المرور ضعيفة. استعمل 6 أحرف على الأقل.';
          break;
        case 'user-not-found':
        case 'wrong-password':
        case 'invalid-credential':
          message = en
              ? 'Incorrect email address or password.'
              : 'البريد الإلكتروني أو كلمة المرور غير صحيحة.';
          break;
        case 'network-request-failed':
          message = en
              ? 'Check your internet connection and try again.'
              : 'تحقق من اتصال الإنترنت وحاول مجدداً.';
          break;
        default:
          message = en
              ? 'Could not complete the operation: ${e.message ?? e.code}'
              : 'تعذر إتمام العملية: ${e.message ?? e.code}';
      }

      if (mounted) {
        setState(() {
          _success = false;
          _message = message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _success = false;
          _message = en ? 'Error: $e' : 'حدث خطأ: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = appLocale.value.languageCode == 'en';
    return Directionality(
      textDirection: appLocale.value.languageCode == 'ar'
          ? TextDirection.rtl
          : TextDirection.ltr,
      child: Scaffold(
        appBar: AppBar(
          title: Text(en ? 'Passenger Account' : 'حساب الراكب'),
          backgroundColor: const Color(0xFF173B32),
          foregroundColor: Colors.white,
          actions: [languageSwitch()],
        ),
        body: ListView(
          padding: const EdgeInsets.all(22),
          children: [
            const Icon(
              Icons.account_circle,
              size: 75,
              color: Color(0xFFDAA520),
            ),
            const SizedBox(height: 15),
            Text(
              _loginMode
                  ? (en ? 'Log In' : 'تسجيل الدخول')
                  : (en ? 'Create Account' : 'إنشاء حساب جديد'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 23,
                fontWeight: FontWeight.bold,
                color: Color(0xFF173B32),
              ),
            ),
            const SizedBox(height: 22),
            Form(
              key: _formKey,
              child: Column(
                children: [
                  if (!_loginMode) ...[
                    TextFormField(
                      controller: _nameController,
                      decoration: InputDecoration(
                        labelText: en ? 'Full Name' : 'الاسم الكامل',
                        prefixIcon: Icon(Icons.person),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? en
                              ? 'Enter your full name'
                              : 'أدخل الاسم الكامل'
                          : null,
                    ),
                    const SizedBox(height: 15),
                    TextFormField(
                      controller: _phoneController,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.left,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        labelText: en ? 'Phone Number' : 'رقم الهاتف',
                        prefixIcon: Icon(Icons.phone),
                        border: OutlineInputBorder(),
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? en
                              ? 'Enter your phone number'
                              : 'أدخل رقم الهاتف'
                          : null,
                    ),
                    const SizedBox(height: 15),
                  ],
                  TextFormField(
                    controller: _emailController,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: en ? 'Email Address' : 'البريد الإلكتروني',
                      prefixIcon: Icon(Icons.email),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => v == null || !v.contains('@')
                        ? en
                            ? 'Enter a valid email address'
                            : 'أدخل بريداً إلكترونياً صحيحاً'
                        : null,
                  ),
                  const SizedBox(height: 15),
                  TextFormField(
                    controller: _passwordController,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: en ? 'Password' : 'كلمة المرور',
                      prefixIcon: Icon(Icons.lock),
                      border: OutlineInputBorder(),
                    ),
                    validator: (v) => v == null || v.length < 6
                        ? en
                            ? 'Password must be at least 6 characters'
                            : 'كلمة المرور يجب أن تكون 6 أحرف على الأقل'
                        : null,
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _busy ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF173B32),
                        foregroundColor: Colors.white,
                      ),
                      child: _busy
                          ? const CircularProgressIndicator(color: Colors.white)
                          : Text(
                              _loginMode
                                  ? (en ? 'Log In' : 'دخول')
                                  : (en ? 'Create Account' : 'إنشاء الحساب'),
                              style: const TextStyle(fontSize: 17),
                            ),
                    ),
                  ),
                ],
              ),
            ),
            if (_message != null) ...[
              const SizedBox(height: 18),
              Text(
                _message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _success ? Colors.green : Colors.red,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            const SizedBox(height: 15),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      setState(() {
                        _loginMode = !_loginMode;
                        _message = null;
                        _success = false;
                      });
                    },
              child: Text(
                _loginMode
                    ? en
                        ? 'Don’t have an account? Create one'
                        : 'ليس لديك حساب؟ أنشئ حساباً جديداً'
                    : en
                        ? 'Already have an account? Log in'
                        : 'لديك حساب بالفعل؟ سجل الدخول',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class MainEntryScreen extends StatefulWidget {
  const MainEntryScreen({super.key});

  @override
  State<MainEntryScreen> createState() => _MainEntryScreenState();
}

class _MainEntryScreenState extends LocaleAwareState<MainEntryScreen> {
  @override
  Widget build(BuildContext context) {
    final en = appLocale.value.languageCode == 'en';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Golden Louage'),
        actions: [languageSwitch()],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.directions_bus,
                  size: 76,
                  color: Color(0xFFDAA520),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Golden Louage',
                  style: TextStyle(fontSize: 27, fontWeight: FontWeight.bold),
                ),
                const ActiveAdsBanner(),
                const SizedBox(height: 16),
                const SizedBox(height: 32),
                _entryButton(
                  context,
                  en ? 'Administration' : 'الإدارة',
                  Icons.admin_panel_settings,
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const RoleLoginScreen(isAdmin: true),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _entryButton(
                  context,
                  en ? 'Driver' : 'اللواج (السائق)',
                  Icons.directions_car,
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const RoleLoginScreen(isAdmin: false),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _entryButton(
                  context,
                  en ? 'Passenger' : 'المسافر',
                  Icons.person,
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const PassengerHome()),
                  ),
                ),
                const SizedBox(height: 14),
                _entryButton(
                  context,
                  en ? 'For Advertising' : 'للإشهار',
                  Icons.business,
                  () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const CompanyPortalScreen(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _entryButton(
    BuildContext context,
    String label,
    IconData icon,
    VoidCallback onPressed,
  ) {
    return SizedBox(
      width: double.infinity,
      height: 58,
      child: FilledButton.icon(
        onPressed: onPressed,
        icon: Icon(icon),
        label: Text(label, style: const TextStyle(fontSize: 18)),
      ),
    );
  }
}

class RoleLoginScreen extends StatefulWidget {
  final bool isAdmin;

  const RoleLoginScreen({super.key, required this.isAdmin});

  @override
  State<RoleLoginScreen> createState() => _RoleLoginScreenState();
}

class _RoleLoginScreenState extends LocaleAwareState<RoleLoginScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();

  bool _busy = false;
  String? _message;
  bool _success = false;

  bool get _en => appLocale.value.languageCode == 'en';

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _login() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _busy = true;
      _message = null;
      _success = false;
    });

    bool verified = false;

    try {
      final credential = await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: _email.text.trim(),
        password: _password.text,
      );

      final token = await credential.user!.getIdToken(true);
      if (token == null || token.isEmpty) {
        throw Exception(
          _en
              ? 'Could not obtain login token.'
              : 'تعذر الحصول على رمز تسجيل الدخول.',
        );
      }

      final path = widget.isAdmin ? '/drivers' : '/drivers/me';
      final response = await http.get(
        Uri.parse('$_apiUrl$path'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 25));

      dynamic decoded;
      try {
        decoded = jsonDecode(response.body);
      } catch (_) {
        throw Exception(
          _en ? 'Invalid server response.' : 'استجابة غير صالحة من الخادم.',
        );
      }

      if (decoded is! Map ||
          decoded['success'] != true ||
          response.statusCode < 200 ||
          response.statusCode >= 300) {
        throw Exception(
          decoded is Map
              ? decoded['error']?.toString() ??
                  (_en
                      ? 'Account verification failed.'
                      : 'فشل التحقق من الحساب.')
              : (_en
                  ? 'Account verification failed.'
                  : 'فشل التحقق من الحساب.'),
        );
      }

      bool driverApproved = false;
      String result;

      if (widget.isAdmin) {
        if (decoded['drivers'] is! List) {
          throw Exception(
            _en
                ? 'This account is not an administrator.'
                : 'هذا الحساب لا يملك صلاحية الإدارة.',
          );
        }
        result = _en
            ? 'Administrator account verified successfully.'
            : 'تم التحقق من صلاحية الإدارة بنجاح.';
      } else {
        final driver = decoded['driver'];
        if (driver is! Map || driver['role'] != 'driver') {
          throw Exception(
            _en
                ? 'This account is not registered as a driver.'
                : 'هذا الحساب غير مسجل كسائق.',
          );
        }

        final status = driver['status']?.toString() ?? 'unknown';

        switch (status) {
          case 'approved':
            driverApproved = true;
            result =
                _en ? 'Your driver account is approved.' : 'حساب السائق معتمد.';
            break;
          case 'pending':
            result = _en
                ? 'Your application is waiting for approval.'
                : 'طلب انضمامك في انتظار موافقة الإدارة.';
            break;
          case 'rejected':
            result = _en
                ? 'Your driver application was rejected.'
                : 'تم رفض طلب انضمامك كسائق.';
            break;
          case 'suspended':
            result = _en
                ? 'Your driver account is suspended.'
                : 'اعتماد حسابك معلّق.';
            break;
          default:
            result =
                _en ? 'Driver status: $status' : 'حالة حساب السائق: $status';
        }
      }

      verified = true;
      if (!mounted) return;

      if (!widget.isAdmin && driverApproved) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const DriverTripsScreen()),
        );
        return;
      }

      if (widget.isAdmin) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(builder: (_) => const AdminDashboardScreen()),
        );
        return;
      }

      setState(() {
        _success = true;
        _message = result;
      });
    } catch (error) {
      if (!verified) {
        await FirebaseAuth.instance.signOut();
      }
      if (!mounted) return;
      setState(() {
        _success = false;
        _message = error.toString().replaceFirst('Exception: ', '');
      });
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.isAdmin
        ? (_en ? 'Administrator login' : 'دخول الإدارة')
        : (_en ? 'Driver login' : 'دخول السائق');

    return Scaffold(
      appBar: AppBar(title: Text(title), actions: [languageSwitch()]),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Form(
              key: _formKey,
              child: Column(
                children: [
                  Icon(
                    widget.isAdmin
                        ? Icons.admin_panel_settings
                        : Icons.directions_car,
                    size: 65,
                    color: const Color(0xFFDAA520),
                  ),
                  const SizedBox(height: 24),
                  TextFormField(
                    controller: _email,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: _en ? 'Email' : 'البريد الإلكتروني',
                      border: const OutlineInputBorder(),
                    ),
                    validator: (value) => value == null || !value.contains('@')
                        ? (_en
                            ? 'Enter a valid email.'
                            : 'أدخل بريداً إلكترونياً صحيحاً.')
                        : null,
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    controller: _password,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: _en ? 'Password' : 'كلمة المرور',
                      border: const OutlineInputBorder(),
                    ),
                    validator: (value) => value == null || value.isEmpty
                        ? (_en ? 'Enter your password.' : 'أدخل كلمة المرور.')
                        : null,
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: FilledButton(
                      onPressed: _busy ? null : _login,
                      child: _busy
                          ? const CircularProgressIndicator()
                          : Text(_en ? 'Log in' : 'تسجيل الدخول'),
                    ),
                  ),
                  if (_message != null) ...[
                    const SizedBox(height: 20),
                    Text(
                      _message!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: _success ? Colors.green : Colors.red,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class DriverTripsScreen extends StatefulWidget {
  const DriverTripsScreen({super.key});

  @override
  State<DriverTripsScreen> createState() => _DriverTripsScreenState();
}

class _DriverTripsScreenState extends LocaleAwareState<DriverTripsScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  List<Map<String, dynamic>> _trips = [];
  List<Map<String, dynamic>> _driverBookings = [];
  final Set<String> _bookingActions = {};

  bool _loading = true;
  bool _busy = false;
  String? _message;
  Timer? _gpsTimer;
  String? _trackingTripId;

  bool get _en => appLocale.value.languageCode == 'en';

  @override
  void initState() {
    super.initState();
    _loadTrips();
  }

  @override
  void dispose() {
    _gpsTimer?.cancel();
    super.dispose();
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception(
        _en ? 'Please sign in again.' : 'يرجى تسجيل الدخول مجدداً.',
      );
    }

    final token = await user.getIdToken(true);
    if (token == null || token.isEmpty) {
      throw Exception(
        _en ? 'Login token unavailable.' : 'تعذر الحصول على رمز الدخول.',
      );
    }

    final uri = Uri.parse('$_apiUrl$path');
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

    final response = method == 'GET'
        ? await http
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 25))
        : await http
            .post(
              uri,
              headers: headers,
              body: jsonEncode(body ?? <String, dynamic>{}),
            )
            .timeout(const Duration(seconds: 25));

    dynamic data;
    try {
      data = jsonDecode(response.body);
    } catch (_) {
      throw Exception(
        _en ? 'Invalid server response.' : 'استجابة الخادم غير صالحة.',
      );
    }

    if (data is! Map ||
        data['success'] != true ||
        response.statusCode < 200 ||
        response.statusCode >= 300) {
      throw Exception(
        data is Map
            ? data['error']?.toString() ??
                (_en ? 'Request failed.' : 'فشل الطلب.')
            : (_en ? 'Request failed.' : 'فشل الطلب.'),
      );
    }
    return Map<String, dynamic>.from(data);
  }

  String _tripId(Map<String, dynamic> trip) {
    return (trip['id'] ?? trip['tripId'] ?? trip['documentId'] ?? '')
        .toString();
  }

  String _bookingId(Map<String, dynamic> booking) {
    return (booking['id'] ??
            booking['bookingId'] ??
            booking['documentId'] ??
            '')
        .toString();
  }

  Future<void> _loadDriverBookings() async {
    try {
      final data = await _request('GET', '/bookings/driver');
      final raw = data['bookings'];
      final bookings = raw is List
          ? raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];

      if (mounted) {
        setState(() => _driverBookings = bookings);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _respondToBooking(
    Map<String, dynamic> booking,
    String action,
  ) async {
    final id = _bookingId(booking);
    if (id.isEmpty || _bookingActions.contains(id)) return;

    setState(() => _bookingActions.add(id));
    try {
      await _request(
        'POST',
        '/bookings/${Uri.encodeComponent(id)}/respond',
        body: {'action': action},
      );

      if (mounted) {
        setState(() {
          _message = action == 'accept'
              ? (_en ? 'Booking accepted.' : 'تم قبول طلب الحجز.')
              : (_en ? 'Booking rejected.' : 'تم رفض طلب الحجز.');
        });
      }

      await _loadDriverBookings();
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _bookingActions.remove(id));
    }
  }

  Future<void> _loadTrips() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _message = null;
      });
    }

    try {
      final data = await _request('GET', '/trips/mine');
      await _loadDriverBookings();

      final raw = data['trips'];
      final trips = raw is List
          ? raw
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList()
          : <Map<String, dynamic>>[];

      if (!mounted) return;
      setState(() {
        _trips = trips;
        _loading = false;
      });

      final started = trips.where((t) => t['status'] == 'started').toList();
      if (started.isNotEmpty && _trackingTripId == null) {
        final id = _tripId(started.first);
        if (id.isNotEmpty) {
          await _startTracking(id);
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _message = e.toString().replaceFirst('Exception: ', '');
      });
    }
  }

  Future<bool> _ensureLocationPermission() async {
    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      throw Exception(_en ? 'Please enable GPS.' : 'يرجى تشغيل GPS.');
    }

    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }

    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      throw Exception(
        _en
            ? 'Location permission is required.'
            : 'يلزم السماح للتطبيق بالوصول إلى الموقع.',
      );
    }
    return true;
  }

  Future<void> _sendLocation(String tripId) async {
    try {
      await _ensureLocationPermission();
      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );

      await _request(
        'POST',
        '/trips/${Uri.encodeComponent(tripId)}/location',
        body: {'latitude': position.latitude, 'longitude': position.longitude},
      );

      if (mounted) {
        setState(() {
          _message = _en ? 'Live location updated.' : 'تم تحديث الموقع بنجاح.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = (_en ? 'GPS unavailable: ' : 'الموقع غير متاح: ') +
              e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _startTracking(String tripId) async {
    _gpsTimer?.cancel();
    _trackingTripId = tripId;

    await _sendLocation(tripId);
    if (!mounted || _trackingTripId != tripId) return;

    if (_gpsTimer == null) {
      _gpsTimer = Timer.periodic(const Duration(minutes: 1), (_) {
        if (_trackingTripId == tripId) {
          _sendLocation(tripId);
        }
      });
    }
  }

  Future<void> _startTrip(String tripId) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });

    try {
      await _request('POST', '/trips/${Uri.encodeComponent(tripId)}/start');
      await _startTracking(tripId);
      await _loadTrips();
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _completeTrip(String tripId) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });

    try {
      await _request('POST', '/trips/${Uri.encodeComponent(tripId)}/complete');
      _gpsTimer?.cancel();
      _gpsTimer = null;
      _trackingTripId = null;
      if (mounted) {
        setState(() {
          _message = _en ? 'Trip completed.' : 'تم إكمال الرحلة وإيقاف GPS.';
        });
      }
      await _loadTrips();
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = e.toString().replaceFirst('Exception: ', '');
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _statusLabel(dynamic status) {
    switch (status?.toString()) {
      case 'open':
        return _en ? 'Open' : 'مفتوحة';
      case 'scheduled':
        return _en ? 'Scheduled' : 'مبرمجة';
      case 'started':
        return _en ? 'Started' : 'انطلقت';
      case 'completed':
        return _en ? 'Completed' : 'مكتملة';
      case 'cancelled':
        return _en ? 'Cancelled' : 'ملغاة';
      default:
        return status?.toString() ?? '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = _en;

    return Scaffold(
      appBar: AppBar(
        title: Text(en ? 'My trips' : 'رحلاتي'),
        actions: [
          IconButton(onPressed: _loadTrips, icon: const Icon(Icons.refresh)),
          languageSwitch(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _loadTrips,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_message != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        _message!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                    ),
                  if (_driverBookings.any((b) => b['status'] == 'pending')) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 8, bottom: 12),
                      child: Text(
                        en ? 'Pending booking requests' : 'طلبات الحجز الجديدة',
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    ..._driverBookings
                        .where((b) => b['status'] == 'pending')
                        .map((booking) {
                      final bookingId = _bookingId(booking);
                      final passenger = (booking['passengerName'] ??
                              booking['passengerDisplayName'] ??
                              booking['name'] ??
                              '')
                          .toString();
                      final seat = booking['seatNumber']?.toString() ?? '';
                      final origin = booking['origin']?.toString() ?? '';
                      final destination =
                          booking['destination']?.toString() ?? '';
                      final busy = _bookingActions.contains(bookingId);

                      return Card(
                        margin: const EdgeInsets.only(bottom: 10),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                passenger.isEmpty
                                    ? (en ? 'Passenger' : 'المسافر')
                                    : passenger,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                              if (seat.isNotEmpty)
                                Text('${en ? 'Seat' : 'المقعد'}: $seat'),
                              if (origin.isNotEmpty || destination.isNotEmpty)
                                Text('$origin ← $destination'),
                              const SizedBox(height: 10),
                              Row(
                                children: [
                                  Expanded(
                                    child: FilledButton(
                                      onPressed: busy || bookingId.isEmpty
                                          ? null
                                          : () => _respondToBooking(
                                                booking,
                                                'accept',
                                              ),
                                      child: Text(en ? 'Accept' : 'قبول'),
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: OutlinedButton(
                                      onPressed: busy || bookingId.isEmpty
                                          ? null
                                          : () => _respondToBooking(
                                                booking,
                                                'reject',
                                              ),
                                      child: Text(en ? 'Reject' : 'رفض'),
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  ],
                  if (!_trips.any((trip) => trip['status'] == 'started')) ...[
                    const ActiveAdsBanner(),
                    const SizedBox(height: 12),
                  ],
                  if (_trips.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        en ? 'No trips found.' : 'لا توجد رحلات.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ..._trips.map((trip) {
                    final id = _tripId(trip);
                    final status = trip['status']?.toString();
                    final origin = trip['origin']?.toString() ?? '';
                    final destination = trip['destination']?.toString() ?? '';
                    final registration =
                        trip['vehicleRegistration']?.toString() ??
                            trip['registrationNumber']?.toString() ??
                            '';

                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '$origin  ←  $destination',
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '${en ? 'Status' : 'الحالة'}: ${_statusLabel(status)}',
                            ),
                            if (registration.isNotEmpty)
                              Text(
                                '${en ? 'Vehicle' : 'السيارة'}: $registration',
                              ),
                            if (trip['departureAt'] != null)
                              Text(
                                '${en ? 'Departure' : 'موعد الانطلاق'}: ${trip['departureAt']}',
                              ),
                            const SizedBox(height: 12),
                            if (status == 'open' || status == 'scheduled')
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: _busy || id.isEmpty
                                      ? null
                                      : () => _startTrip(id),
                                  icon: const Icon(Icons.play_arrow),
                                  label: Text(en ? 'Start trip' : 'بدء الرحلة'),
                                ),
                              ),
                            if (status == 'started')
                              SizedBox(
                                width: double.infinity,
                                child: FilledButton.icon(
                                  onPressed: _busy || id.isEmpty
                                      ? null
                                      : () => _completeTrip(id),
                                  icon: const Icon(Icons.flag),
                                  label: Text(
                                    en ? 'Complete trip' : 'إكمال الرحلة',
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
    );
  }
}

class AdminDashboardScreen extends StatefulWidget {
  const AdminDashboardScreen({super.key});

  @override
  State<AdminDashboardScreen> createState() => _AdminDashboardScreenState();
}

class _AdminDashboardScreenState
    extends LocaleAwareState<AdminDashboardScreen> {
  static const List<_AdminSectionItem> _sections = [
    _AdminSectionItem('السفريات', 'Trips', Icons.route),
    _AdminSectionItem(
      'السائقون المعتمدون',
      'Approved drivers',
      Icons.verified_user,
    ),
    _AdminSectionItem(
      'السائقون المنتظرون للموافقة',
      'Pending drivers',
      Icons.hourglass_top,
    ),
    _AdminSectionItem(
      'السائقون المرفوضون',
      'Rejected drivers',
      Icons.person_off,
    ),
    _AdminSectionItem(
      'السائقون المعلّقون',
      'Suspended drivers',
      Icons.pause_circle,
    ),
    _AdminSectionItem('إدارة السيارات', 'Vehicles', Icons.directions_car),
    _AdminSectionItem(
      'طلبات إيقاف السائقين',
      'Driver stop requests',
      Icons.pause_circle,
    ),
    _AdminSectionItem('الرحلات الجارية', 'Ongoing trips', Icons.directions_bus),
    _AdminSectionItem('الرحلات المنجزة', 'Completed trips', Icons.task_alt),
    _AdminSectionItem('الرحلات الموقوفة', 'Stopped trips', Icons.stop_circle),
    _AdminSectionItem('المسافرون', 'Passengers', Icons.people),
    _AdminSectionItem('إدارة الإعلانات', 'Advertisements', Icons.campaign),
    _AdminSectionItem(
        'طلبات الإشهار', 'Advertising Requests', Icons.assignment),
    _AdminSectionItem(
      'إعدادات الدفع للإشهار',
      'Advertising Payment Settings',
      Icons.account_balance,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final en = appLocale.value.languageCode == 'en';

    return Scaffold(
      appBar: AppBar(
        title: Text(en ? 'Administration' : 'لوحة الإدارة'),
        actions: [
          languageSwitch(),
          IconButton(
            tooltip: en ? 'Log out' : 'تسجيل الخروج',
            icon: const Icon(Icons.logout),
            onPressed: () async {
              await FirebaseAuth.instance.signOut();
              if (!context.mounted) return;
              Navigator.of(context).pushAndRemoveUntil(
                MaterialPageRoute(builder: (_) => const MainEntryScreen()),
                (route) => false,
              );
            },
          ),
        ],
      ),
      body: GridView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: _sections.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          childAspectRatio: 1.25,
        ),
        itemBuilder: (context, index) {
          final section = _sections[index];
          return Card(
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => section.en == 'Advertising Payment Settings'
                        ? const AdminAdvertisingPaymentSettingsScreen()
                        : AdminSectionScreen(
                            title: en ? section.en : section.ar,
                          ),
                  ),
                );
              },
              child: Padding(
                padding: const EdgeInsets.all(10),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      section.icon,
                      size: 34,
                      color: const Color(0xFFDAA520),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      en ? section.en : section.ar,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class AdminAdvertisingPaymentSettingsScreen extends StatefulWidget {
  const AdminAdvertisingPaymentSettingsScreen({super.key});

  @override
  State<AdminAdvertisingPaymentSettingsScreen> createState() =>
      _AdminAdvertisingPaymentSettingsScreenState();
}

class _AdminAdvertisingPaymentSettingsScreenState
    extends LocaleAwareState<AdminAdvertisingPaymentSettingsScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  bool get _en => appLocale.value.languageCode == 'en';

  final _accountName = TextEditingController();
  final _bankName = TextEditingController();
  final _rib = TextEditingController();
  final _iban = TextEditingController();
  final _instructions = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  @override
  void dispose() {
    _accountName.dispose();
    _bankName.dispose();
    _rib.dispose();
    _iban.dispose();
    _instructions.dispose();
    super.dispose();
  }

  Future<Map<String, dynamic>> _request(
    String method, [
    Map<String, dynamic> payload = const {},
  ]) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception(
          _en ? 'Please sign in again.' : 'يرجى تسجيل الدخول مجدداً.');
    }

    final token = await user.getIdToken(true);
    if (token == null || token.isEmpty) {
      throw Exception(
          _en ? 'Login token unavailable.' : 'تعذر الحصول على رمز الدخول.');
    }

    final uri = Uri.parse('$_apiUrl/admin/advertising-payment-settings');
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

    final response = method == 'GET'
        ? await http.get(uri, headers: headers).timeout(
              const Duration(seconds: 25),
            )
        : await http
            .patch(
              uri,
              headers: headers,
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 25));

    final data = jsonDecode(response.body);
    if (data is! Map ||
        data['success'] != true ||
        response.statusCode < 200 ||
        response.statusCode >= 300) {
      throw Exception(
        data is Map
            ? data['error']?.toString() ??
                (_en ? 'Request failed.' : 'فشل الطلب.')
            : (_en ? 'Invalid server response.' : 'استجابة الخادم غير صالحة.'),
      );
    }
    return Map<String, dynamic>.from(data);
  }

  Future<void> _loadSettings() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final data = await _request('GET');
      final raw = data['settings'];
      if (raw is! Map) {
        throw Exception(
            _en ? 'Invalid settings.' : 'بيانات الإعدادات غير صالحة.');
      }
      final settings = Map<String, dynamic>.from(raw);

      _accountName.text = (settings['accountName'] ?? '').toString();
      _bankName.text = (settings['bankName'] ?? '').toString();
      _rib.text = (settings['rib'] ?? '').toString();
      _iban.text = (settings['iban'] ?? '').toString();
      _instructions.text = (settings['instructions'] ?? '').toString();

      if (!mounted) return;
      setState(() => _loading = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _saveSettings() async {
    setState(() => _saving = true);
    try {
      await _request('PATCH', {
        'accountName': _accountName.text.trim(),
        'bankName': _bankName.text.trim(),
        'rib': _rib.text.trim(),
        'iban': _iban.text.trim(),
        'instructions': _instructions.text.trim(),
      });

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text(_en ? 'Payment settings saved.' : 'تم حفظ بيانات الدفع.'),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(
    TextEditingController controller,
    String label, {
    int maxLines = 1,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: TextField(
        controller: controller,
        maxLines: maxLines,
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          alignLabelWithHint: maxLines > 1,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
            _en ? 'Advertising Payment Settings' : 'إعدادات الدفع للإشهار'),
        actions: [languageSwitch()],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _loadSettings,
                          child: Text(_en ? 'Retry' : 'إعادة المحاولة'),
                        ),
                      ],
                    ),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      _en
                          ? 'These details will be shown to advertisers after their requests are approved.'
                          : 'ستظهر هذه البيانات للمعلنين بعد الموافقة على طلباتهم.',
                    ),
                    const SizedBox(height: 20),
                    _field(_accountName,
                        _en ? 'Account holder name' : 'اسم صاحب الحساب'),
                    _field(_bankName, _en ? 'Bank name' : 'اسم البنك'),
                    _field(_rib, 'RIB'),
                    _field(_iban, 'IBAN'),
                    _field(
                      _instructions,
                      _en ? 'Transfer instructions' : 'تعليمات التحويل',
                      maxLines: 4,
                    ),
                    const SizedBox(height: 8),
                    FilledButton.icon(
                      onPressed: _saving ? null : _saveSettings,
                      icon: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save),
                      label: Text(_en ? 'Save settings' : 'حفظ الإعدادات'),
                    ),
                  ],
                ),
    );
  }
}

class _AdminSectionItem {
  final String ar;
  final String en;
  final IconData icon;

  const _AdminSectionItem(this.ar, this.en, this.icon);
}

class AdminSectionScreen extends StatefulWidget {
  final String title;
  const AdminSectionScreen({super.key, required this.title});

  @override
  State<AdminSectionScreen> createState() => _AdminSectionScreenState();
}

class _AdminSectionScreenState extends LocaleAwareState<AdminSectionScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  bool get _en => appLocale.value.languageCode == 'en';
  String get _localizedTitle {
    const translations = {
      'السفريات': 'Trips',
      'Trips': 'السفريات',
      'السائقون المعتمدون': 'Approved drivers',
      'Approved drivers': 'السائقون المعتمدون',
      'السائقون المنتظرون للموافقة': 'Pending drivers',
      'Pending drivers': 'السائقون المنتظرون للموافقة',
      'السائقون المرفوضون': 'Rejected drivers',
      'Rejected drivers': 'السائقون المرفوضون',
      'السائقون المعلّقون': 'Suspended drivers',
      'السائقون المعلقون': 'Suspended drivers',
      'Suspended drivers': 'السائقون المعلّقون',
      'إدارة السيارات': 'Vehicles',
      'Vehicles': 'إدارة السيارات',
      'طلبات إيقاف السائقين': 'Driver stop requests',
      'Driver stop requests': 'طلبات إيقاف السائقين',
      'الرحلات الجارية': 'Ongoing trips',
      'Ongoing trips': 'الرحلات الجارية',
      'الرحلات المنجزة': 'Completed trips',
      'Completed trips': 'الرحلات المنجزة',
      'الرحلات الموقوفة': 'Stopped trips',
      'Stopped trips': 'الرحلات الموقوفة',
      'المسافرون': 'Passengers',
      'Passengers': 'المسافرون',
      'إدارة الإعلانات': 'Advertisements',
      'Advertisements': 'إدارة الإعلانات',
      'طلبات الإشهار': 'Advertising Requests',
      'Advertising Requests': 'طلبات الإشهار',
    };
    final english = {
      'Trips',
      'Approved drivers',
      'Pending drivers',
      'Rejected drivers',
      'Suspended drivers',
      'Vehicles',
      'Driver stop requests',
      'Ongoing trips',
      'Completed trips',
      'Stopped trips',
      'Passengers',
      'Advertisements',
      'Advertising Requests',
    };
    final mapped = translations[widget.title] ?? widget.title;
    return _en
        ? (english.contains(widget.title) ? widget.title : mapped)
        : (english.contains(widget.title) ? mapped : widget.title);
  }

  bool get _pending =>
      widget.title == 'السائقون المنتظرون للموافقة' ||
      widget.title == 'Pending drivers';

  String? get _driverStatus {
    final title = widget.title;
    if (title == 'السائقون المعتمدون' || title == 'Approved drivers') {
      return 'approved';
    }
    if (title == 'السائقون المرفوضون' || title == 'Rejected drivers') {
      return 'rejected';
    }
    if (title == 'السائقون المعلّقون' ||
        title == 'السائقون المعلقون' ||
        title == 'Suspended drivers') {
      return 'suspended';
    }
    return null;
  }

  bool get _driverList => _driverStatus != null;

  bool get _tripSection =>
      widget.title == 'السفريات' ||
      widget.title == 'Trips' ||
      widget.title == 'الرحلات الجارية' ||
      widget.title == 'Ongoing trips' ||
      widget.title == 'الرحلات المنجزة' ||
      widget.title == 'Completed trips' ||
      widget.title == 'الرحلات الموقوفة' ||
      widget.title == 'Stopped trips';

  String? get _tripStatus {
    if (widget.title == 'الرحلات الجارية' || widget.title == 'Ongoing trips') {
      return 'started';
    }
    if (widget.title == 'الرحلات المنجزة' ||
        widget.title == 'Completed trips') {
      return 'completed';
    }
    if (widget.title == 'الرحلات الموقوفة' || widget.title == 'Stopped trips') {
      return 'cancelled';
    }
    return null;
  }

  bool get _vehicleSection =>
      widget.title == 'إدارة السيارات' || widget.title == 'Vehicles';

  bool get _driverStopRequestsSection =>
      widget.title == 'طلبات إيقاف السائقين' ||
      widget.title == 'Driver stop requests';

  bool get _passengerSection =>
      widget.title == 'المسافرون' || widget.title == 'Passengers';

  bool get _adsSection =>
      widget.title == 'إدارة الإعلانات' || widget.title == 'Advertisements';

  bool get _advertiserRequestsSection =>
      widget.title == 'طلبات الإشهار' || widget.title == 'Advertising Requests';

  bool _loading = true;
  String? _error;
  List<dynamic> _applications = [];

  @override
  void initState() {
    super.initState();
    if (_pending ||
        _driverList ||
        _tripSection ||
        _vehicleSection ||
        _driverStopRequestsSection ||
        _passengerSection ||
        _adsSection ||
        _advertiserRequestsSection) {
      _load();
    } else {
      _loading = false;
    }
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, dynamic> payload = const {},
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      throw Exception(
        _en ? 'Please sign in again.' : 'يرجى تسجيل الدخول مجدداً.',
      );
    }
    final token = await user.getIdToken(true);
    if (token == null || token.isEmpty) {
      throw Exception(
        _en ? 'Login token unavailable.' : 'تعذر الحصول على رمز الدخول.',
      );
    }

    final uri = Uri.parse('$_apiUrl$path');
    final headers = {
      'Authorization': 'Bearer $token',
      'Content-Type': 'application/json',
    };

    final response = method == 'GET'
        ? await http
            .get(uri, headers: headers)
            .timeout(const Duration(seconds: 25))
        : method == 'PATCH'
            ? await http
                .patch(
                  uri,
                  headers: headers,
                  body: jsonEncode(payload),
                )
                .timeout(const Duration(seconds: 25))
            : await http
                .post(
                  uri,
                  headers: headers,
                  body: jsonEncode(payload),
                )
                .timeout(const Duration(seconds: 25));

    dynamic data;
    try {
      data = jsonDecode(response.body);
    } catch (_) {
      throw Exception(
        _en ? 'Invalid server response.' : 'استجابة الخادم غير صالحة.',
      );
    }

    if (data is! Map ||
        data['success'] != true ||
        response.statusCode < 200 ||
        response.statusCode >= 300) {
      throw Exception(
        data is Map
            ? data['error']?.toString() ??
                (_en ? 'Request failed.' : 'فشل الطلب.')
            : (_en ? 'Request failed.' : 'فشل الطلب.'),
      );
    }
    return Map<String, dynamic>.from(data);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final isDriverList = _driverList;
      final path = _advertiserRequestsSection
          ? '/admin/advertiser-requests'
          : _adsSection
              ? '/admin/ads'
              : (_passengerSection
                  ? '/admin/passengers'
                  : (_tripSection
                      ? '/admin/trips'
                      : (_driverStopRequestsSection
                          ? '/admin/driver-stop-requests'
                          : (_vehicleSection
                              ? '/admin/vehicles'
                              : (isDriverList
                                  ? '/drivers'
                                  : '/drivers/applications')))));
      final data = await _request('GET', path);
      final key = _advertiserRequestsSection
          ? 'requests'
          : _adsSection
              ? 'ads'
              : (_passengerSection
                  ? 'passengers'
                  : (_tripSection
                      ? 'trips'
                      : (_driverStopRequestsSection
                          ? 'requests'
                          : (_vehicleSection
                              ? 'vehicles'
                              : (isDriverList ? 'drivers' : 'applications')))));
      if (data[key] is! List) {
        throw Exception(
          _en ? 'Invalid server list.' : 'قائمة الخادم غير صالحة.',
        );
      }

      final items = (data[key] as List).where((raw) {
        if (raw is! Map) return false;
        if (_tripSection) {
          return _tripStatus == null ||
              raw['status']?.toString().toLowerCase() == _tripStatus;
        }
        if (_vehicleSection ||
            _driverStopRequestsSection ||
            _passengerSection ||
            _adsSection ||
            _advertiserRequestsSection) return true;
        if (!isDriverList) return true;
        return raw['status']?.toString().toLowerCase() == _driverStatus;
      }).toList();

      if (!mounted) return;
      setState(() {
        _applications = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  String _id(Map item) {
    for (final key in ['id', 'requestId', 'uid', 'userId']) {
      final value = item[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  String _name(Map item) {
    for (final key in [
      'driverName',
      'fullName',
      'name',
      'displayName',
      'username',
      'email',
    ]) {
      final value = item[key]?.toString().trim() ?? '';
      if (value.isNotEmpty) return value;
    }
    if (_passengerSection) {
      return _en ? 'Passenger' : 'مسافر';
    }
    return _en ? 'Driver application' : 'طلب سائق';
  }

  Future<void> _editAd([Map? ad]) async {
    final editing = ad != null;
    final company = TextEditingController(
      text: (ad?['companyName'] ?? '').toString(),
    );
    final title = TextEditingController(
      text: (ad?['title'] ?? '').toString(),
    );
    final media = TextEditingController(
      text: (ad?['mediaUrl'] ?? '').toString(),
    );
    final click = TextEditingController(
      text: (ad?['clickUrl'] ?? '').toString(),
    );
    final starts = TextEditingController(
      text: (ad?['startsAt'] ?? DateTime.now().toUtc().toIso8601String())
          .toString(),
    );
    final ends = TextEditingController(
      text: (ad?['endsAt'] ??
              DateTime.now()
                  .toUtc()
                  .add(const Duration(days: 30))
                  .toIso8601String())
          .toString(),
    );
    String type = (ad?['mediaType'] ?? 'image').toString();
    bool enabled = !editing || ad['enabled'] == true;

    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: Text(_en
                ? (editing ? 'Edit advertisement' : 'New advertisement')
                : (editing ? 'تعديل الإعلان' : 'إعلان جديد')),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: company,
                    decoration: InputDecoration(
                      labelText: _en ? 'Company name' : 'اسم الشركة',
                    ),
                  ),
                  TextField(
                    controller: title,
                    decoration: InputDecoration(
                      labelText: _en ? 'Advertisement title' : 'عنوان الإعلان',
                    ),
                  ),
                  DropdownButtonFormField<String>(
                    initialValue: type,
                    decoration: InputDecoration(
                      labelText: _en ? 'Media type' : 'نوع الوسيط',
                    ),
                    items: [
                      DropdownMenuItem(
                        value: 'image',
                        child: Text(_en ? 'Image' : 'صورة'),
                      ),
                      DropdownMenuItem(
                        value: 'video',
                        child: Text(_en ? 'Video' : 'فيديو'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v != null) setDialogState(() => type = v);
                    },
                  ),
                  TextField(
                    controller: media,
                    decoration: InputDecoration(
                      labelText:
                          _en ? 'Media HTTPS URL' : 'رابط الصورة أو الفيديو',
                    ),
                  ),
                  TextField(
                    controller: click,
                    decoration: InputDecoration(
                      labelText:
                          _en ? 'Click URL (optional)' : 'رابط النقر (اختياري)',
                    ),
                  ),
                  TextField(
                    controller: starts,
                    decoration: InputDecoration(
                      labelText: _en
                          ? 'Start date (ISO 8601)'
                          : 'تاريخ البداية (ISO 8601)',
                    ),
                  ),
                  TextField(
                    controller: ends,
                    decoration: InputDecoration(
                      labelText: _en
                          ? 'End date (ISO 8601)'
                          : 'تاريخ النهاية (ISO 8601)',
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_en ? 'Enabled' : 'مفعّل'),
                    value: enabled,
                    onChanged: (v) => setDialogState(() => enabled = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(_en ? 'Cancel' : 'إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(_en ? 'Save' : 'حفظ'),
              ),
            ],
          ),
        ),
      );

      if (confirmed != true) return;

      final startDate = DateTime.tryParse(starts.text.trim());
      final endDate = DateTime.tryParse(ends.text.trim());
      final mediaUrl = media.text.trim();
      final clickUrl = click.text.trim();

      if (company.text.trim().isEmpty ||
          mediaUrl.isEmpty ||
          !mediaUrl.startsWith('https://') ||
          (clickUrl.isNotEmpty && !clickUrl.startsWith('https://')) ||
          startDate == null ||
          endDate == null ||
          !endDate.isAfter(startDate)) {
        throw Exception(_en
            ? 'Check company, HTTPS links, and dates.'
            : 'تحقق من اسم الشركة والروابط وتواريخ الإعلان.');
      }

      final payload = {
        'companyName': company.text.trim(),
        'title': title.text.trim(),
        'mediaType': type,
        'mediaUrl': mediaUrl,
        'clickUrl': clickUrl,
        'startsAt': startDate.toUtc().toIso8601String(),
        'endsAt': endDate.toUtc().toIso8601String(),
        'enabled': enabled,
      };

      final id = editing ? _id(Map<String, dynamic>.from(ad)) : '';
      if (editing && id.isEmpty) {
        throw Exception('Advertisement ID is missing.');
      }

      await _request(
        editing ? 'PATCH' : 'POST',
        editing ? '/admin/ads/${Uri.encodeComponent(id)}' : '/admin/ads',
        payload: payload,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_en ? 'Advertisement saved.' : 'تم حفظ الإعلان.'),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
        ),
      );
    } finally {
      company.dispose();
      title.dispose();
      media.dispose();
      click.dispose();
      starts.dispose();
      ends.dispose();
    }
  }

  Future<void> _toggleAd(Map item) async {
    final id = _id(item);
    if (id.isEmpty) return;

    try {
      await _request(
        'PATCH',
        '/admin/ads/${Uri.encodeComponent(id)}',
        payload: {'enabled': item['enabled'] != true},
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  Future<void> _reviewAdvertiserRequest(Map item, String action) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final note = TextEditingController();
    final approved = action == 'approve';

    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          approved
              ? (_en
                  ? 'Approve advertising request?'
                  : 'الموافقة على طلب الإشهار؟')
              : (_en ? 'Reject advertising request?' : 'رفض طلب الإشهار؟'),
        ),
        content: TextField(
          controller: note,
          maxLines: 3,
          decoration: InputDecoration(
            labelText:
                _en ? 'Manager note (optional)' : 'ملاحظة المدير (اختيارية)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, note.text.trim()),
            child: Text(approved
                ? (_en ? 'Approve' : 'موافقة')
                : (_en ? 'Reject' : 'رفض')),
          ),
        ],
      ),
    );
    note.dispose();

    if (result == null) return;

    try {
      await _request(
        'PATCH',
        '/admin/advertiser-requests/${Uri.encodeComponent(id)}',
        payload: {
          'action': action,
          'managerNote': result,
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(approved
              ? (_en ? 'Request approved.' : 'تمت الموافقة على الطلب.')
              : (_en ? 'Request rejected.' : 'تم رفض الطلب.')),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _publishAdvertiserRequest(Map item) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_en ? 'Publish advertisement?' : 'نشر الإعلان؟'),
        content: Text(
          _en
              ? 'The advertisement will become active.'
              : 'سيتم تفعيل الإعلان وبدء مدة حملته.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_en ? 'Publish' : 'نشر'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await _request(
        'POST',
        '/admin/advertiser-requests/${Uri.encodeComponent(id)}/publish',
        payload: {},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_en ? 'Advertisement published.' : 'تم نشر الإعلان.'),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  Future<void> _cancelAdvertiserRequest(Map item) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_en ? 'Stop advertisement?' : 'إيقاف الإشهار؟'),
        content: Text(
          _en
              ? 'The advertisement will immediately stop appearing. Its request and media will be preserved.'
              : 'سيتوقف ظهور الإعلان فوراً، مع الاحتفاظ بالطلب والصور والفيديوهات.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_en ? 'Keep active' : 'تراجع'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_en ? 'Stop now' : 'إيقاف الآن'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await _request(
        'POST',
        '/admin/advertiser-requests/${Uri.encodeComponent(id)}/cancel',
        payload: {},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _en ? 'Advertisement stopped.' : 'تم إيقاف الإشهار.',
          ),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
        ),
      );
    }
  }

  Future<void> _confirmAdvertiserPayment(Map item) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final note = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_en ? 'Confirm payment?' : 'تأكيد الدفع؟'),
        content: TextField(
          controller: note,
          maxLines: 3,
          decoration: InputDecoration(
            labelText:
                _en ? 'Manager note (optional)' : 'ملاحظة المدير (اختيارية)',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, note.text.trim()),
            child: Text(_en ? 'Confirm payment' : 'تأكيد الدفع'),
          ),
        ],
      ),
    );
    note.dispose();

    if (result == null) return;

    try {
      await _request(
        'PATCH',
        '/admin/advertiser-requests/${Uri.encodeComponent(id)}/payment',
        payload: {'managerNote': result},
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_en ? 'Payment confirmed.' : 'تم تأكيد الدفع.'),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _decide(Map item, bool approve) async {
    final id = _id(item);
    if (id.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _en
                ? 'Driver ID is missing.'
                : 'معرّف السائق غير موجود في بيانات الخادم.',
          ),
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          approve
              ? (_en ? 'Approve driver?' : 'قبول السائق؟')
              : (_en ? 'Reject application?' : 'رفض الطلب؟'),
        ),
        content: Text(_name(item)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              approve ? (_en ? 'Approve' : 'قبول') : (_en ? 'Reject' : 'رفض'),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _request('POST', '/drivers/$id/${approve ? 'approve' : 'reject'}');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            approve
                ? (_en ? 'Driver approved.' : 'تمت الموافقة على السائق.')
                : (_en ? 'Application rejected.' : 'تم رفض الطلب.'),
          ),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _approveDriverStopRequest(Map item) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          _en ? 'Approve driver stop request?' : 'الموافقة على إيقاف السائق؟',
        ),
        content: Text(_name(item)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_en ? 'Approve and execute' : 'الموافقة والتنفيذ'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _request('POST', '/admin/driver-stop-requests/$id/approve');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _en
                ? 'Driver stop request executed.'
                : 'تم تنفيذ طلب إيقاف السائق.',
          ),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _suspendDriver(Map item) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(_en ? 'Suspend this driver?' : 'تعليق اعتماد هذا السائق؟'),
        content: Text(_name(item)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_en ? 'Suspend' : 'تعليق'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _request('POST', '/drivers/$id/suspend');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_en ? 'Driver suspended.' : 'تم تعليق اعتماد السائق.'),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  Future<void> _vehicleAction(Map item, String action) async {
    final id = _id(item);
    if (id.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          action == 'approve'
              ? (_en ? 'Approve vehicle?' : 'الموافقة على السيارة؟')
              : action == 'reject'
                  ? (_en ? 'Reject vehicle?' : 'رفض السيارة؟')
                  : (_en ? 'Suspend vehicle?' : 'تعليق السيارة؟'),
        ),
        content: Text(
          '${item['registrationNumber'] ?? item['plateNumber'] ?? ''}\n'
          '${item['vehicleType'] ?? item['type'] ?? ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(_en ? 'Cancel' : 'إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(_en ? 'Confirm' : 'تأكيد'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      await _request('POST', '/admin/vehicles/$id/$action');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_en ? 'Vehicle updated.' : 'تم تحديث حالة السيارة.'),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString().replaceFirst('Exception: ', ''))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_pending &&
        !_driverList &&
        !_tripSection &&
        !_vehicleSection &&
        !_driverStopRequestsSection &&
        !_passengerSection &&
        !_adsSection &&
        !_advertiserRequestsSection) {
      return Scaffold(
        appBar: AppBar(
          title: Text(_localizedTitle),
          actions: [languageSwitch()],
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              _en
                  ? 'This section has not been connected to the server yet.'
                  : 'هذا القسم لم يُربط بالخادم بعد.',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 17),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(_localizedTitle),
        actions: [
          IconButton(
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh),
          ),
          if (_adsSection)
            IconButton(
              tooltip: _en ? 'Add advertisement' : 'إضافة إعلان',
              onPressed: _loading ? null : () => _editAd(),
              icon: const Icon(Icons.add_a_photo),
            ),
          languageSwitch(),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(_error!, textAlign: TextAlign.center),
                      ),
                      FilledButton(
                        onPressed: _load,
                        child: Text(_en ? 'Retry' : 'إعادة المحاولة'),
                      ),
                    ],
                  ),
                )
              : _applications.isEmpty
                  ? Center(
                      child: Text(
                        _tripSection
                            ? (_en
                                ? 'No trips in this list.'
                                : 'لا توجد رحلات في هذه القائمة.')
                            : _vehicleSection
                                ? (_en
                                    ? 'No vehicles in this list.'
                                    : 'لا توجد سيارات في هذه القائمة.')
                                : _driverStopRequestsSection
                                    ? (_en
                                        ? 'No pending stop requests.'
                                        : 'لا توجد طلبات إيقاف معلقة.')
                                    : _advertiserRequestsSection
                                        ? (_en
                                            ? 'No advertising requests.'
                                            : 'لا توجد طلبات إشهار حالياً.')
                                        : _adsSection
                                            ? (_en
                                                ? 'No advertisements yet.'
                                                : 'لا توجد إعلانات حالياً.')
                                            : _passengerSection
                                                ? (_en
                                                    ? 'No passengers registered yet.'
                                                    : 'لا يوجد مسافرون مسجلون حالياً.')
                                                : _en
                                                    ? (_pending
                                                        ? 'No pending driver applications.'
                                                        : 'No drivers in this list.')
                                                    : (_pending
                                                        ? 'لا توجد طلبات سائقين في الانتظار.'
                                                        : 'لا يوجد سائقون في هذه القائمة.'),
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _load,
                      child: ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: _applications.length,
                        itemBuilder: (context, index) {
                          final raw = _applications[index];
                          if (raw is! Map) return const SizedBox.shrink();
                          final item = Map<String, dynamic>.from(raw);
                          final id = _id(item);

                          if (_advertiserRequestsSection) {
                            final advertiser =
                                (item['advertiserName'] ?? '').toString();
                            final title = (item['title'] ?? '').toString();
                            final description =
                                (item['description'] ?? '').toString();
                            final phone = (item['phone'] ?? '').toString();
                            final email = (item['email'] ?? '').toString();
                            final status = (item['status'] ?? '').toString();
                            final mediaUrl =
                                (item['mediaUrl'] ?? '').toString();
                            final mediaType =
                                (item['mediaType'] ?? '').toString();
                            final campaignDuration =
                                (item['campaignDuration'] ?? '').toString();
                            final campaignUnit =
                                (item['campaignUnit'] ?? '').toString();
                            final displayDuration =
                                (item['displayDuration'] ?? '').toString();
                            final displayUnit =
                                (item['displayUnit'] ?? '').toString();
                            final paymentStatus =
                                (item['paymentStatus'] ?? '').toString();
                            final paymentReference =
                                (item['paymentReference'] ?? '').toString();
                            final proofUrl =
                                (item['proofUrl'] ?? '').toString();
                            final managerNote =
                                (item['managerNote'] ?? '').toString();

                            final pendingReview = status == 'pending_review';
                            final paymentReview = status == 'payment_review' &&
                                paymentStatus == 'submitted';

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      advertiser.isEmpty
                                          ? (_en ? 'Advertiser' : 'المعلن')
                                          : advertiser,
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 17,
                                      ),
                                    ),
                                    if (title.isNotEmpty) Text(title),
                                    if (description.isNotEmpty)
                                      SelectableText(
                                        '${_en ? 'Full content' : 'المحتوى الكامل'}: $description',
                                      ),
                                    if (mediaUrl.isNotEmpty &&
                                        (mediaType == 'image' ||
                                            mediaType == 'video'))
                                      _AdminAdPreview(
                                        mediaUrl: mediaUrl,
                                        isVideo: mediaType == 'video',
                                      ),
                                    if (phone.isNotEmpty)
                                      SelectableText(
                                          '${_en ? 'Phone' : 'الهاتف'}: $phone'),
                                    if (email.isNotEmpty)
                                      SelectableText(
                                          '${_en ? 'Email' : 'البريد'}: $email'),
                                    Text(
                                        '${_en ? 'Status' : 'الحالة'}: $status'),
                                    Text(
                                      '${_en ? 'Campaign duration' : 'مدة الحملة'}: '
                                      '$campaignDuration $campaignUnit',
                                    ),
                                    Text(
                                      '${_en ? 'Display duration' : 'مدة العرض'}: '
                                      '$displayDuration $displayUnit',
                                    ),
                                    if (mediaType.isNotEmpty)
                                      Text(
                                          '${_en ? 'Media type' : 'نوع الوسيط'}: $mediaType'),
                                    if (mediaUrl.isNotEmpty)
                                      SelectableText(
                                          '${_en ? 'Media URL' : 'رابط الوسيط'}: $mediaUrl'),
                                    Text(
                                      '${_en ? 'Payment status' : 'حالة الدفع'}: $paymentStatus',
                                    ),
                                    if (paymentReference.isNotEmpty)
                                      SelectableText(
                                        '${_en ? 'Transfer reference' : 'مرجع التحويل'}: $paymentReference',
                                      ),
                                    if (proofUrl.isNotEmpty) ...[
                                      SelectableText(
                                        '${_en ? 'Payment proof' : 'إثبات الدفع'}: $proofUrl',
                                      ),
                                      TextButton.icon(
                                        onPressed: () async {
                                          final uri = Uri.tryParse(proofUrl);
                                          if (uri == null || uri.scheme != 'https') {
                                            return;
                                          }
                                          try {
                                            await launchUrl(
                                              uri,
                                              mode: LaunchMode.externalApplication,
                                            );
                                          } catch (e) {
                                            debugPrint('Payment proof link error: $e');
                                          }
                                        },
                                        icon: const Icon(Icons.open_in_new),
                                        label: Text(
                                          _en ? 'Open payment proof' : 'فتح إثبات الدفع',
                                        ),
                                      ),
                                    ],
                                    if (managerNote.isNotEmpty)
                                      Text(
                                          '${_en ? 'Manager note' : 'ملاحظة المدير'}: $managerNote'),
                                    if (pendingReview || paymentReview)
                                      const Divider(),
                                    if (pendingReview)
                                      Wrap(
                                        spacing: 8,
                                        children: [
                                          FilledButton.icon(
                                            onPressed: _loading
                                                ? null
                                                : () =>
                                                    _reviewAdvertiserRequest(
                                                        item, 'approve'),
                                            icon: const Icon(Icons.check),
                                            label: Text(
                                                _en ? 'Approve' : 'موافقة'),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: _loading
                                                ? null
                                                : () =>
                                                    _reviewAdvertiserRequest(
                                                        item, 'reject'),
                                            icon: const Icon(Icons.close),
                                            label: Text(_en ? 'Reject' : 'رفض'),
                                          ),
                                        ],
                                      ),
                                    if (status == 'ready_to_publish' &&
                                        paymentStatus == 'confirmed')
                                      FilledButton.icon(
                                        onPressed: _loading
                                            ? null
                                            : () =>
                                                _publishAdvertiserRequest(item),
                                        icon: const Icon(Icons.publish),
                                        label: Text(
                                          _en
                                              ? 'Publish advertisement'
                                              : 'نشر الإعلان',
                                        ),
                                      ),
                                    if (paymentReview)
                                      FilledButton.icon(
                                        onPressed: _loading
                                            ? null
                                            : () =>
                                                _confirmAdvertiserPayment(item),
                                        icon: const Icon(Icons.payments),
                                        label: Text(
                                          _en
                                              ? 'Confirm payment'
                                              : 'تأكيد الدفع',
                                        ),
                                      ),
                                    if (status == 'published')
                                      OutlinedButton.icon(
                                        onPressed: _loading
                                            ? null
                                            : () =>
                                                _cancelAdvertiserRequest(item),
                                        icon: const Icon(
                                            Icons.stop_circle_outlined),
                                        label: Text(
                                          _en
                                              ? 'Stop advertisement'
                                              : 'إلغاء الإشهار',
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (_adsSection) {
                            final company =
                                (item['companyName'] ?? '').toString();
                            final title = (item['title'] ?? '').toString();
                            final mediaType =
                                (item['mediaType'] ?? 'image').toString();
                            final status = (item['status'] ?? '').toString();
                            final mediaUrl =
                                (item['mediaUrl'] ?? '').toString();
                            final clickUrl =
                                (item['clickUrl'] ?? '').toString();
                            final enabled = item['enabled'] == true;
                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      company,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold),
                                    ),
                                    if (title.isNotEmpty) Text(title),
                                    Text(
                                      '${_en ? 'Media' : 'الوسيط'}: $mediaType  •  '
                                      '${_en ? 'Status' : 'الحالة'}: $status',
                                    ),
                                    Text(
                                      '${_en ? 'Enabled' : 'مفعّل'}: '
                                      '${enabled ? (_en ? 'Yes' : 'نعم') : (_en ? 'No' : 'لا')}',
                                    ),
                                    SelectableText(
                                      '${_en ? 'Media URL' : 'رابط الوسيط'}: $mediaUrl',
                                    ),
                                    if (clickUrl.isNotEmpty)
                                      SelectableText(
                                        '${_en ? 'Click URL' : 'رابط النقر'}: $clickUrl',
                                      ),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.end,
                                      children: [
                                        TextButton.icon(
                                          onPressed: _loading
                                              ? null
                                              : () => _editAd(item),
                                          icon: const Icon(Icons.edit),
                                          label: Text(_en ? 'Edit' : 'تعديل'),
                                        ),
                                        TextButton.icon(
                                          onPressed: _loading
                                              ? null
                                              : () => _toggleAd(item),
                                          icon: Icon(enabled
                                              ? Icons.pause
                                              : Icons.play_arrow),
                                          label: Text(
                                            enabled
                                                ? (_en ? 'Disable' : 'إيقاف')
                                                : (_en ? 'Enable' : 'تفعيل'),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (_tripSection) {
                            final status =
                                (item['status'] ?? '').toString().toLowerCase();
                            final driverName =
                                (item['driverName'] ?? '').toString().trim();
                            final registration =
                                (item['vehicleRegistration'] ?? '')
                                    .toString()
                                    .trim();
                            final vehicleType =
                                (item['vehicleType'] ?? '').toString().trim();
                            final origin =
                                (item['origin'] ?? '').toString().trim();
                            final destination =
                                (item['destination'] ?? '').toString().trim();
                            final departureAt =
                                (item['departureAt'] ?? '').toString().trim();
                            final occupied = item['occupiedSeatNumbers'] is List
                                ? (item['occupiedSeatNumbers'] as List).length
                                : 0;
                            final available = item['availableSeatNumbers']
                                    is List
                                ? (item['availableSeatNumbers'] as List).length
                                : 0;
                            final statusLabel = status == 'open'
                                ? (_en ? 'Open' : 'مفتوحة')
                                : status == 'scheduled'
                                    ? (_en ? 'Scheduled' : 'مجدولة')
                                    : status == 'started'
                                        ? (_en ? 'Ongoing' : 'جارية')
                                        : status == 'completed'
                                            ? (_en ? 'Completed' : 'منجزة')
                                            : status == 'cancelled'
                                                ? (_en
                                                    ? 'Stopped / cancelled'
                                                    : 'موقوفة / ملغاة')
                                                : status;

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '${_en ? 'Trip' : 'رحلة'}: $id',
                                      style: const TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 16,
                                      ),
                                    ),
                                    if (driverName.isNotEmpty)
                                      Text(
                                          '${_en ? 'Driver' : 'السائق'}: $driverName'),
                                    Text(
                                      '${_en ? 'Vehicle registration' : 'الرقم المنجمي'}: ${registration.isEmpty ? (_en ? 'Unavailable' : 'غير متوفر') : registration}',
                                    ),
                                    if (vehicleType.isNotEmpty)
                                      Text(
                                        '${_en ? 'Vehicle type' : 'نوع السيارة'}: $vehicleType',
                                      ),
                                    Text(
                                      '${_en ? 'Route' : 'المسار'}: ${origin.isEmpty ? '—' : origin} → ${destination.isEmpty ? '—' : destination}',
                                    ),
                                    if (departureAt.isNotEmpty)
                                      Text(
                                        '${_en ? 'Departure' : 'موعد الانطلاق'}: $departureAt',
                                      ),
                                    Text(
                                        '${_en ? 'Status' : 'الحالة'}: $statusLabel'),
                                    Text(
                                      '${_en ? 'Occupied seats' : 'المقاعد المشغولة'}: $occupied / 8',
                                    ),
                                    Text(
                                      '${_en ? 'Available seats' : 'المقاعد المتاحة'}: $available / 8',
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (_driverStopRequestsSection) {
                            final reason =
                                (item['reason'] ?? '').toString().trim();
                            final createdAt =
                                (item['createdAt'] ?? '').toString().trim();

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _name(item),
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (reason.isNotEmpty)
                                      Text(
                                          '${_en ? 'Reason' : 'السبب'}: $reason'),
                                    if (createdAt.isNotEmpty)
                                      Text(
                                        '${_en ? 'Request date' : 'تاريخ الطلب'}: $createdAt',
                                      ),
                                    const SizedBox(height: 12),
                                    SizedBox(
                                      width: double.infinity,
                                      child: FilledButton.icon(
                                        onPressed: id.isEmpty
                                            ? null
                                            : () =>
                                                _approveDriverStopRequest(item),
                                        icon: const Icon(Icons.check_circle),
                                        label: Text(
                                          _en
                                              ? 'Approve and execute'
                                              : 'الموافقة والتنفيذ',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (_passengerSection) {
                            final email =
                                (item['email'] ?? '').toString().trim();
                            final phone =
                                (item['phone'] ?? '').toString().trim();
                            final status =
                                (item['status'] ?? '').toString().trim();
                            final createdAt =
                                (item['createdAt'] ?? '').toString().trim();

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _name(item),
                                      style: const TextStyle(
                                        fontSize: 17,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (phone.isNotEmpty)
                                      Text(
                                          '${_en ? 'Phone' : 'الهاتف'}: $phone'),
                                    if (email.isNotEmpty)
                                      Text(
                                        '${_en ? 'Email' : 'البريد الإلكتروني'}: $email',
                                      ),
                                    if (status.isNotEmpty)
                                      Text(
                                          '${_en ? 'Status' : 'الحالة'}: $status'),
                                    if (createdAt.isNotEmpty)
                                      Text(
                                        '${_en ? 'Registration date' : 'تاريخ التسجيل'}: $createdAt',
                                      ),
                                  ],
                                ),
                              ),
                            );
                          }

                          if (_vehicleSection) {
                            final status = item['status']?.toString() ?? '';
                            final registration = (item['registrationNumber'] ??
                                    item['plateNumber'] ??
                                    item['registration'] ??
                                    '')
                                .toString();
                            final vehicleType =
                                (item['vehicleType'] ?? item['type'] ?? '')
                                    .toString();

                            return Card(
                              child: Padding(
                                padding: const EdgeInsets.all(14),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      registration.isEmpty
                                          ? (_en
                                              ? 'Registration unavailable'
                                              : 'الرقم المنجمي غير متوفر')
                                          : registration,
                                      style: const TextStyle(
                                        fontSize: 18,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                    if (vehicleType.isNotEmpty)
                                      Text(vehicleType),
                                    Text(
                                        '${_en ? 'Status' : 'الحالة'}: $status'),
                                    if (status == 'pending')
                                      Row(
                                        children: [
                                          Expanded(
                                            child: FilledButton(
                                              onPressed: id.isEmpty
                                                  ? null
                                                  : () => _vehicleAction(
                                                      item, 'approve'),
                                              child: Text(
                                                  _en ? 'Approve' : 'موافقة'),
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: OutlinedButton(
                                              onPressed: id.isEmpty
                                                  ? null
                                                  : () => _vehicleAction(
                                                      item, 'reject'),
                                              child:
                                                  Text(_en ? 'Reject' : 'رفض'),
                                            ),
                                          ),
                                        ],
                                      ),
                                    if (status == 'approved')
                                      SizedBox(
                                        width: double.infinity,
                                        child: OutlinedButton.icon(
                                          onPressed: id.isEmpty
                                              ? null
                                              : () => _vehicleAction(
                                                  item, 'suspend'),
                                          icon: const Icon(Icons.block),
                                          label: Text(
                                            _en
                                                ? 'Suspend vehicle'
                                                : 'تعليق السيارة',
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            );
                          }

                          return Card(
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _name(item),
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if ((item['email']?.toString() ?? '')
                                      .isNotEmpty)
                                    Text(item['email'].toString()),
                                  if ((item['phone']?.toString() ?? '')
                                      .isNotEmpty)
                                    Text(item['phone'].toString()),
                                  const SizedBox(height: 12),
                                  if (_pending) ...[
                                    Row(
                                      children: [
                                        Expanded(
                                          child: FilledButton.icon(
                                            onPressed: id.isEmpty
                                                ? null
                                                : () => _decide(item, true),
                                            icon: const Icon(Icons.check),
                                            label:
                                                Text(_en ? 'Approve' : 'قبول'),
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: OutlinedButton.icon(
                                            onPressed: id.isEmpty
                                                ? null
                                                : () => _decide(item, false),
                                            icon: const Icon(Icons.close),
                                            label: Text(_en ? 'Reject' : 'رفض'),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                  if (_driverStatus == 'approved')
                                    SizedBox(
                                      width: double.infinity,
                                      child: OutlinedButton.icon(
                                        onPressed: id.isEmpty
                                            ? null
                                            : () => _suspendDriver(item),
                                        icon: const Icon(Icons.block),
                                        label: Text(
                                          _en
                                              ? 'Suspend driver'
                                              : 'تعليق اعتماد السائق',
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}

class ActiveAdsBanner extends StatefulWidget {
  const ActiveAdsBanner({super.key});

  @override
  State<ActiveAdsBanner> createState() => _ActiveAdsBannerState();
}

class _ActiveAdsBannerState extends State<ActiveAdsBanner>
    with WidgetsBindingObserver {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  List<Map<String, dynamic>> _ads = [];
  bool _loading = true;
  int _activeIndex = 0;
  final PageController _pageController = PageController();
  Timer? _rotationTimer;
  Timer? _refreshTimer;
  bool _refreshingAds = false;
  bool _appResumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadAds();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 60),
      (_) {
        if (_appResumed && mounted) {
          _loadAds();
        }
      },
    );
  }

  void _scheduleRotation() {
    _rotationTimer?.cancel();
    if (_appResumed == false || mounted == false || _ads.length < 2) return;

    final ad = _ads[_activeIndex];
    final value = int.tryParse(ad['displayDuration']?.toString() ?? '') ?? 10;
    final amount = value < 1 ? 1 : value;
    final unit = ad['displayUnit']?.toString() ?? 'seconds';
    final duration = unit == 'minutes'
        ? Duration(minutes: amount)
        : Duration(seconds: amount);

    _rotationTimer = Timer(duration, () {
      if (mounted == false ||
          _appResumed == false ||
          _pageController.hasClients == false) return;
      final next = (_activeIndex + 1) % _ads.length;
      _pageController.animateToPage(
        next,
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeInOut,
      );
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appResumed = state == AppLifecycleState.resumed;
    if (_appResumed) {
      _loadAds();
    } else {
      _rotationTimer?.cancel();
    }
  }

  Future<void> _loadAds() async {
    if (_refreshingAds || !mounted) return;
    _refreshingAds = true;

    try {
      final response = await http
          .get(Uri.parse('$_apiUrl/ads/active'))
          .timeout(const Duration(seconds: 15));

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final rawAds = data is Map ? data['ads'] : null;

        if (rawAds is List) {
          _ads = rawAds
              .whereType<Map>()
              .map((item) => Map<String, dynamic>.from(item))
              .where((ad) =>
                  ad['mediaType'] == 'text' ||
                  (['image', 'video'].contains(ad['mediaType']) &&
                      (ad['mediaUrl']?.toString() ?? '')
                          .startsWith('https://')))
              .toList();
        }
      }
    } catch (e) {
      debugPrint('Ads loading error: $e');
    }

    _refreshingAds = false;

    if (mounted) {
      setState(() {
        _loading = false;
        if (_ads.isEmpty || _activeIndex >= _ads.length) {
          _activeIndex = 0;
          if (_pageController.hasClients) {
            _pageController.jumpToPage(0);
          }
        }
      });
      _scheduleRotation();
    }
  }

  Future<void> _openAd(Map<String, dynamic> ad) async {
    final clickLink = ad['clickUrl']?.toString().trim() ?? '';
    final mediaLink = ad['mediaUrl']?.toString().trim() ?? '';
    final link = clickLink.isNotEmpty
        ? clickLink
        : (_isSharedMediaLink(mediaLink) ? mediaLink : '');

    if (link.isEmpty) return;

    final uri = Uri.tryParse(link);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
      return;
    }

    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('Ad link error: $e');
    }
  }

  @override
  void dispose() {
    _rotationTimer?.cancel();
    _refreshTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || _ads.isEmpty) {
      return Container(
        height: 88,
        margin: const EdgeInsets.symmetric(vertical: 6),
        decoration: BoxDecoration(
          color: Colors.black12,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.black12),
        ),
        child: Center(
          child: Text(
            _loading
                ? 'جاري تحميل الإعلانات...'
                : 'مساحة إعلانية / Advertising space',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.black54),
          ),
        ),
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 190,
          child: PageView.builder(
            controller: _pageController,
            itemCount: _ads.length,
            onPageChanged: (index) {
              setState(() => _activeIndex = index);
              _scheduleRotation();
            },
            itemBuilder: (context, index) {
              final ad = _ads[index];

              return GestureDetector(
                onTap: () => _openAd(ad),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: Colors.black12,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      if (ad['mediaType'] == 'text')
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(20),
                          color: Theme.of(context).colorScheme.primaryContainer,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Text(
                                ad['title']?.toString() ?? '',
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onPrimaryContainer,
                                ),
                              ),
                              const SizedBox(height: 10),
                              Text(
                                ad['description']?.toString() ?? '',
                                textAlign: TextAlign.center,
                                maxLines: 4,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onPrimaryContainer,
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        _AdMedia(
                          key: ValueKey('${ad['id']}_${ad['mediaUrl']}'),
                          mediaUrl: ad['mediaUrl'].toString(),
                          isVideo: ad['mediaType'] == 'video',
                          active: index == _activeIndex,
                        ),
                      Positioned(
                        right: 8,
                        bottom: 8,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            ad['companyName']?.toString() ?? '',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
        if (_ads.length > 1)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(
                _ads.length,
                (index) => Container(
                  width: 7,
                  height: 7,
                  margin: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: index == _activeIndex
                        ? Theme.of(context).colorScheme.primary
                        : Colors.grey,
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _AdminAdPreview extends StatefulWidget {
  final String mediaUrl;
  final bool isVideo;

  const _AdminAdPreview({
    required this.mediaUrl,
    required this.isVideo,
  });

  @override
  State<_AdminAdPreview> createState() => _AdminAdPreviewState();
}

class _AdminAdPreviewState extends State<_AdminAdPreview> {
  VideoPlayerController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    if (widget.isVideo && !_isSharedMediaLink(widget.mediaUrl)) _initialize();
  }

  Future<void> _initialize() async {
    try {
      final controller =
          VideoPlayerController.networkUrl(Uri.parse(widget.mediaUrl));
      _controller = controller;
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {});
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isSharedMediaLink(widget.mediaUrl)) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: Colors.black12,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            children: [
              Icon(
                widget.isVideo ? Icons.video_library : Icons.image,
                size: 42,
              ),
              const SizedBox(height: 8),
              const Text('رابط مشاركة خارجي / External share link'),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: () => _openSharedMediaLink(widget.mediaUrl),
                icon: const Icon(Icons.open_in_new),
                label: const Text('فتح لمعاينة الوسيط / Open preview'),
              ),
            ],
          ),
        ),
      );
    }

    if (!widget.isVideo) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Image.network(
          widget.mediaUrl,
          height: 230,
          width: double.infinity,
          fit: BoxFit.contain,
          errorBuilder: (_, __, ___) =>
              const Text('تعذر تحميل الصورة / Image unavailable'),
        ),
      );
    }

    if (_failed) {
      return const Text('تعذر تحميل الفيديو / Video unavailable');
    }

    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: controller.value.aspectRatio,
          child: VideoPlayer(controller),
        ),
        Row(
          children: [
            IconButton(
              onPressed: () {
                if (controller.value.isPlaying) {
                  controller.pause();
                } else {
                  controller.play();
                }
                setState(() {});
              },
              icon: Icon(
                controller.value.isPlaying ? Icons.pause : Icons.play_arrow,
              ),
            ),
            const Text('معاينة الفيديو / Video preview'),
          ],
        ),
        VideoProgressIndicator(controller, allowScrubbing: true),
      ],
    );
  }
}

class _AdMedia extends StatefulWidget {
  final String mediaUrl;
  final bool isVideo;
  final bool active;

  const _AdMedia({
    super.key,
    required this.mediaUrl,
    required this.isVideo,
    required this.active,
  });

  @override
  State<_AdMedia> createState() => _AdMediaState();
}

class _AdMediaState extends State<_AdMedia> with WidgetsBindingObserver {
  VideoPlayerController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.active && widget.isVideo &&
        !_isSharedMediaLink(widget.mediaUrl)) {
      _initializeVideo();
    }
  }

  Future<void> _initializeVideo() async {
    try {
      final controller =
          VideoPlayerController.networkUrl(Uri.parse(widget.mediaUrl));

      _controller = controller;
      await controller.initialize();
      await controller.setLooping(true);
      await controller.setVolume(0.8);

      if (!mounted || !widget.active) {
        await controller.pause();
        return;
      }

      setState(() {});
      await controller.play();
    } catch (e) {
      debugPrint('Ad video error: $e');
      if (mounted) {
        setState(() => _failed = true);
      }
    }
  }

  @override
  void didUpdateWidget(covariant _AdMedia oldWidget) {
    super.didUpdateWidget(oldWidget);

    if (oldWidget.active != widget.active) {
      if (widget.active && widget.isVideo &&
          !_isSharedMediaLink(widget.mediaUrl)) {
        if (_controller == null && !_failed) {
          _initializeVideo();
        } else if (_controller?.value.isInitialized == true) {
          _controller!.play();
        }
      } else {
        _controller?.pause();
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        widget.active &&
        _controller?.value.isInitialized == true) {
      _controller!.play();
    } else {
      _controller?.pause();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isSharedMediaLink(widget.mediaUrl)) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                widget.isVideo ? Icons.play_circle_outline : Icons.image,
                size: 48,
                color: Colors.white,
              ),
              const SizedBox(height: 6),
              const Text(
                'اضغط لمشاهدة الإعلان',
                style: TextStyle(color: Colors.white),
              ),
              TextButton.icon(
                onPressed: () => _openSharedMediaLink(widget.mediaUrl),
                icon: const Icon(Icons.open_in_new, color: Colors.white),
                label: const Text(
                  'فتح الإعلان',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (!widget.isVideo) {
      return Image.network(
        widget.mediaUrl,
        fit: BoxFit.cover,
        loadingBuilder: (context, child, progress) {
          if (progress == null) return child;
          return const Center(
            child: CircularProgressIndicator(),
          );
        },
        errorBuilder: (context, error, stack) {
          debugPrint('Ad image error: $error');
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                'فشل تحميل الصورة: $error',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.red),
              ),
            ),
          );
        },
      );
    }

    if (_failed) {
      return const Center(child: Icon(Icons.videocam_off));
    }

    final controller = _controller;

    if (controller == null || !controller.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }

    return Center(
      child: AspectRatio(
        aspectRatio: controller.value.aspectRatio,
        child: VideoPlayer(controller),
      ),
    );
  }
}

Future<FirebaseAuth> getAdvertiserAuth() async {
  final app = Firebase.apps.any((item) => item.name == 'advertiser')
      ? Firebase.app('advertiser')
      : await Firebase.initializeApp(
          name: 'advertiser',
          options: DefaultFirebaseOptions.android,
        );

  return FirebaseAuth.instanceFor(app: app);
}

class CompanyPortalScreen extends StatefulWidget {
  const CompanyPortalScreen({super.key});

  @override
  State<CompanyPortalScreen> createState() => _CompanyPortalScreenState();
}

class _CompanyPortalScreenState extends LocaleAwareState<CompanyPortalScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _contactController = TextEditingController();
  final _phoneController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();

  bool _loginMode = false;
  bool _busy = false;
  bool _success = false;
  String? _message;

  @override
  void dispose() {
    _nameController.dispose();
    _contactController.dispose();
    _phoneController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _busy = true;
      _message = null;
      _success = false;
    });

    final en = appLocale.value.languageCode == 'en';

    try {
      final auth = await getAdvertiserAuth();
      final email = _emailController.text.trim().toLowerCase();
      final password = _passwordController.text;

      if (_loginMode) {
        final credential = await auth.signInWithEmailAndPassword(
          email: email,
          password: password,
        );

        final user = credential.user!;
        final token = await user.getIdToken(true);

        final response = await http.get(
          Uri.parse('$_apiUrl/advertisers/me'),
          headers: {'Authorization': 'Bearer $token'},
        ).timeout(const Duration(seconds: 25));

        final decoded = jsonDecode(response.body);

        if (response.statusCode < 200 ||
            response.statusCode >= 300 ||
            decoded is! Map ||
            decoded['success'] != true ||
            decoded['advertiser'] is! Map ||
            decoded['advertiser']['role'] != 'advertiser') {
          throw Exception(
            decoded is Map
                ? decoded['error'] ??
                    (en
                        ? 'Advertiser account verification failed.'
                        : 'تعذر التحقق من حساب المعلن.')
                : (en
                    ? 'Invalid server response.'
                    : 'استجابة غير صالحة من الخادم.'),
          );
        }

        if (!mounted) return;
        Navigator.pushReplacement(
          context,
          MaterialPageRoute(
            builder: (_) => AdvertiserDashboardScreen(auth: auth),
          ),
        );
      } else {
        final currentUser = auth.currentUser;
        User user;

        if (currentUser != null && currentUser.email?.toLowerCase() == email) {
          user = currentUser;
        } else {
          if (currentUser != null) {
            await auth.signOut();
          }

          final credential = await auth.createUserWithEmailAndPassword(
            email: email,
            password: password,
          );
          user = credential.user!;
        }

        final token = await user.getIdToken(true);

        final response = await http
            .post(
              Uri.parse('$_apiUrl/advertisers/profile'),
              headers: {
                'Content-Type': 'application/json',
                'Authorization': 'Bearer $token',
              },
              body: jsonEncode({
                'advertiserName': _nameController.text.trim(),
                'contactPerson': _contactController.text.trim(),
                'phone': _phoneController.text.trim(),
              }),
            )
            .timeout(const Duration(seconds: 25));

        final decoded = jsonDecode(response.body);

        if (response.statusCode < 200 ||
            response.statusCode >= 300 ||
            decoded is! Map ||
            decoded['success'] != true) {
          throw Exception(
            decoded is Map
                ? decoded['error'] ??
                    (en
                        ? 'Could not create advertiser profile.'
                        : 'تعذر إنشاء ملف المعلن.')
                : (en
                    ? 'Invalid server response.'
                    : 'استجابة غير صالحة من الخادم.'),
          );
        }

        if (!mounted) return;
        setState(() {
          _success = true;
          _message = en
              ? 'Your advertiser account has been created successfully.'
              : 'تم إنشاء حساب المعلن بنجاح.';
        });
      }
    } on FirebaseAuthException catch (e) {
      String message;

      switch (e.code) {
        case 'email-already-in-use':
          message = en
              ? 'This email address is already registered.'
              : 'هذا البريد الإلكتروني مسجل من قبل.';
          break;
        case 'invalid-email':
          message = en
              ? 'The email address is invalid.'
              : 'البريد الإلكتروني غير صحيح.';
          break;
        case 'weak-password':
          message = en
              ? 'Password is too weak. Use at least 6 characters.'
              : 'كلمة المرور ضعيفة. استعمل 6 أحرف على الأقل.';
          break;
        case 'user-not-found':
        case 'wrong-password':
        case 'invalid-credential':
          message = en
              ? 'Incorrect email address or password.'
              : 'البريد الإلكتروني أو كلمة المرور غير صحيحة.';
          break;
        case 'network-request-failed':
          message = en
              ? 'Check your internet connection and try again.'
              : 'تحقق من اتصال الإنترنت وحاول مجدداً.';
          break;
        default:
          message = en
              ? 'Could not complete the operation: ${e.message ?? e.code}'
              : 'تعذر إتمام العملية: ${e.message ?? e.code}';
      }

      if (mounted) {
        setState(() {
          _success = false;
          _message = message;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _success = false;
          _message = en ? 'Error: $e' : 'حدث خطأ: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final en = appLocale.value.languageCode == 'en';

    return Directionality(
      textDirection: en ? TextDirection.ltr : TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: Text(en ? 'For Advertising' : 'للإشهار'),
          backgroundColor: const Color(0xFF173B32),
          foregroundColor: Colors.white,
          actions: [languageSwitch()],
        ),
        body: ListView(
          padding: const EdgeInsets.all(22),
          children: [
            const Icon(
              Icons.campaign,
              size: 75,
              color: Color(0xFFDAA520),
            ),
            const SizedBox(height: 15),
            Text(
              _loginMode
                  ? (en ? 'Log In' : 'تسجيل الدخول')
                  : (en ? 'Create Advertiser Account' : 'إنشاء حساب معلن'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 23,
                fontWeight: FontWeight.bold,
                color: Color(0xFF173B32),
              ),
            ),
            const SizedBox(height: 22),
            Form(
              key: _formKey,
              child: Column(
                children: [
                  if (!_loginMode) ...[
                    TextFormField(
                      controller: _nameController,
                      decoration: InputDecoration(
                        labelText: en ? 'Advertiser Name' : 'اسم المعلن',
                        prefixIcon: const Icon(Icons.person),
                        border: const OutlineInputBorder(),
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? (en ? 'Enter advertiser name' : 'أدخل اسم المعلن')
                          : null,
                    ),
                    const SizedBox(height: 15),
                    TextFormField(
                      controller: _contactController,
                      decoration: InputDecoration(
                        labelText: en
                            ? 'Contact Person (Optional)'
                            : 'الشخص المسؤول (اختياري)',
                        prefixIcon: const Icon(Icons.badge),
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 15),
                    TextFormField(
                      controller: _phoneController,
                      textDirection: TextDirection.ltr,
                      textAlign: TextAlign.left,
                      keyboardType: TextInputType.phone,
                      decoration: InputDecoration(
                        labelText: en ? 'Phone Number' : 'رقم الهاتف',
                        prefixIcon: const Icon(Icons.phone),
                        border: const OutlineInputBorder(),
                      ),
                      validator: (v) => v == null || v.trim().isEmpty
                          ? (en ? 'Enter phone number' : 'أدخل رقم الهاتف')
                          : null,
                    ),
                    const SizedBox(height: 15),
                  ],
                  TextFormField(
                    controller: _emailController,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    keyboardType: TextInputType.emailAddress,
                    decoration: InputDecoration(
                      labelText: en ? 'Email Address' : 'البريد الإلكتروني',
                      prefixIcon: const Icon(Icons.email),
                      border: const OutlineInputBorder(),
                    ),
                    validator: (v) => v == null || !v.contains('@')
                        ? (en
                            ? 'Enter a valid email address'
                            : 'أدخل بريداً إلكترونياً صحيحاً')
                        : null,
                  ),
                  const SizedBox(height: 15),
                  TextFormField(
                    controller: _passwordController,
                    textDirection: TextDirection.ltr,
                    textAlign: TextAlign.left,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: en ? 'Password' : 'كلمة المرور',
                      prefixIcon: const Icon(Icons.lock),
                      border: const OutlineInputBorder(),
                    ),
                    validator: (v) => v == null || v.length < 6
                        ? (en
                            ? 'Password must be at least 6 characters'
                            : 'كلمة المرور يجب أن تكون 6 أحرف على الأقل')
                        : null,
                  ),
                  const SizedBox(height: 22),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      onPressed: _busy ? null : _submit,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF173B32),
                        foregroundColor: Colors.white,
                      ),
                      child: _busy
                          ? const CircularProgressIndicator(
                              color: Colors.white,
                            )
                          : Text(
                              _loginMode
                                  ? (en ? 'Log In' : 'دخول')
                                  : (en ? 'Create Account' : 'إنشاء الحساب'),
                              style: const TextStyle(fontSize: 17),
                            ),
                    ),
                  ),
                ],
              ),
            ),
            if (_message != null) ...[
              const SizedBox(height: 18),
              Text(
                _message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: _success ? Colors.green : Colors.red,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
            const SizedBox(height: 15),
            TextButton(
              onPressed: _busy
                  ? null
                  : () {
                      setState(() {
                        _loginMode = !_loginMode;
                        _message = null;
                        _success = false;
                      });
                    },
              child: Text(
                _loginMode
                    ? (en
                        ? 'Don’t have an account? Create one'
                        : 'ليس لديك حساب؟ أنشئ حساباً جديداً')
                    : (en
                        ? 'Already have an account? Log in'
                        : 'لديك حساب بالفعل؟ سجل الدخول'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AdvertiserDashboardScreen extends StatefulWidget {
  final FirebaseAuth auth;

  const AdvertiserDashboardScreen({
    super.key,
    required this.auth,
  });

  @override
  State<AdvertiserDashboardScreen> createState() =>
      _AdvertiserDashboardScreenState();
}

class _AdvertiserDashboardScreenState extends State<AdvertiserDashboardScreen> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  List<Map<String, dynamic>> _requests = [];
  bool _busy = false;
  String? _error;

  bool get _en => appLocale.value.languageCode == 'en';

  @override
  void initState() {
    super.initState();
    _loadRequests();
  }

  Future<void> _loadRequests() async {
    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final user = widget.auth.currentUser;
      if (user == null) {
        throw Exception('Please log in again.');
      }

      final token = await user.getIdToken(true);
      final response = await http.get(
        Uri.parse('$_apiUrl/advertisers/requests'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 25));

      final data = jsonDecode(response.body);
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          data is! Map ||
          data['success'] != true) {
        throw Exception(
          data is Map ? data['error'] ?? 'Request failed' : 'Invalid response',
        );
      }

      final items = data['requests'];
      if (!mounted) return;

      setState(() {
        _requests = items is List
            ? items
                .whereType<Map>()
                .map(
                  (item) => Map<String, dynamic>.from(item),
                )
                .toList()
            : [];
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _status(String value) {
    if (_en) return value.replaceAll('_', ' ');
    switch (value) {
      case 'pending_review':
        return 'قيد مراجعة المدير';
      case 'awaiting_payment':
        return 'في انتظار الدفع';
      case 'payment_review':
        return 'الدفع قيد المراجعة';
      case 'ready_to_publish':
        return 'جاهز للنشر';
      case 'published':
        return 'تم النشر';
      case 'rejected':
        return 'مرفوض';
      default:
        return value;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_en ? 'Advertiser Dashboard' : 'لوحة المعلن'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: _en
                ? 'New advertising request'
                : '\\u0637\\u0644\\u0628 \\u0625\\u0634\\u0647\\u0627\\u0631 \\u062c\\u062f\\u064a\\u062f',
            onPressed: () async {
              final created = await Navigator.push<bool>(
                context,
                MaterialPageRoute(
                  builder: (_) => AdvertiserRequestForm(auth: widget.auth),
                ),
              );
              if (created == true) _loadRequests();
            },
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _busy ? null : _loadRequests,
          ),
          IconButton(
            icon: const Icon(Icons.logout),
            onPressed: () async {
              await widget.auth.signOut();
              if (mounted) Navigator.pop(context);
            },
          ),
        ],
      ),
      body: _busy && _requests.isEmpty
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Text(_error!))
              : _requests.isEmpty
                  ? Center(
                      child: Text(
                        _en
                            ? 'No advertising requests yet.'
                            : 'لا توجد طلبات إشهار حالياً.',
                      ),
                    )
                  : RefreshIndicator(
                      onRefresh: _loadRequests,
                      child: ListView.builder(
                        padding: const EdgeInsets.all(12),
                        itemCount: _requests.length,
                        itemBuilder: (context, index) {
                          final item = _requests[index];
                          final title = item['title']?.toString() ?? '';
                          final status = item['status']?.toString() ?? '';
                          final bank = item['bankDetails'] is Map
                              ? Map<String, dynamic>.from(item['bankDetails'])
                              : <String, dynamic>{};
                          final requestId = item['id']?.toString() ?? '';
                          final canPay = status == 'awaiting_payment';
                          final hasBank = canPay &&
                              bank.values
                                  .any((v) => v.toString().trim().isNotEmpty);

                          return Card(
                            margin: const EdgeInsets.only(bottom: 12),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    title: Text(title),
                                    subtitle: Text(_status(status)),
                                    trailing: const Icon(Icons.campaign),
                                  ),
                                  if (status == 'payment_review')
                                    Text(_en
                                        ? 'Your payment is being reviewed.'
                                        : 'تم إرسال التحويل وهو الآن قيد مراجعة المدير.'),
                                  if (status == 'ready_to_publish')
                                    Text(_en
                                        ? 'Payment confirmed. Your ad is ready to publish.'
                                        : 'تم تأكيد الدفع. إعلانك جاهز للنشر.'),
                                  if (status == 'published')
                                    Text(_en
                                        ? 'Your advertisement has been published.'
                                        : 'تم نشر إعلانك.'),
                                  if (status == 'rejected')
                                    Text(
                                      (item['managerNote'] ?? '')
                                              .toString()
                                              .isNotEmpty
                                          ? item['managerNote'].toString()
                                          : (_en
                                              ? 'Request rejected.'
                                              : 'تم رفض الطلب.'),
                                    ),
                                  if (hasBank) ...[
                                    const Divider(),
                                    Text(
                                      _en
                                          ? 'Bank transfer details'
                                          : 'بيانات التحويل البنكي',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold),
                                    ),
                                    if ((bank['accountName'] ?? '')
                                        .toString()
                                        .isNotEmpty)
                                      _bankLine(
                                          _en
                                              ? 'Account name'
                                              : 'اسم صاحب الحساب',
                                          bank['accountName'].toString()),
                                    if ((bank['bankName'] ?? '')
                                        .toString()
                                        .isNotEmpty)
                                      _bankLine(_en ? 'Bank' : 'البنك',
                                          bank['bankName'].toString()),
                                    if ((bank['rib'] ?? '')
                                        .toString()
                                        .isNotEmpty)
                                      _bankLine('RIB', bank['rib'].toString()),
                                    if ((bank['iban'] ?? '')
                                        .toString()
                                        .isNotEmpty)
                                      _bankLine(
                                          'IBAN', bank['iban'].toString()),
                                    if ((bank['instructions'] ?? '')
                                        .toString()
                                        .isNotEmpty)
                                      _bankLine(
                                          _en ? 'Instructions' : 'تعليمات',
                                          bank['instructions'].toString()),
                                    const SizedBox(height: 12),
                                    if (requestId.isNotEmpty)
                                      AdvertiserPaymentForm(
                                        auth: widget.auth,
                                        requestId: requestId,
                                        onSubmitted: _loadRequests,
                                      ),
                                  ],
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
    );
  }
}

Widget _bankLine(String label, String value) {
  return Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: SelectableText('$label: $value'),
  );
}

class AdvertiserPaymentForm extends StatefulWidget {
  final FirebaseAuth auth;
  final String requestId;
  final VoidCallback onSubmitted;

  const AdvertiserPaymentForm({
    super.key,
    required this.auth,
    required this.requestId,
    required this.onSubmitted,
  });

  @override
  State<AdvertiserPaymentForm> createState() => _AdvertiserPaymentFormState();
}

class _AdvertiserPaymentFormState extends State<AdvertiserPaymentForm> {
  static const String _apiUrl =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  final _formKey = GlobalKey<FormState>();
  final _reference = TextEditingController();
  final _note = TextEditingController();
  final _proof = TextEditingController();
  bool _busy = false;

  bool get _en => appLocale.value.languageCode == 'en';

  @override
  void dispose() {
    _reference.dispose();
    _note.dispose();
    _proof.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      final user = widget.auth.currentUser;
      if (user == null) throw Exception('Please log in again.');
      final token = await user.getIdToken(true);
      final response = await http
          .post(
            Uri.parse(
                '$_apiUrl/advertisers/requests/${widget.requestId}/payment'),
            headers: {
              'Authorization': 'Bearer $token',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'paymentReference': _reference.text.trim(),
              'transferNote': _note.text.trim(),
              'proofUrl': _proof.text.trim(),
            }),
          )
          .timeout(const Duration(seconds: 25));

      final data = jsonDecode(response.body);
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          data is! Map ||
          data['success'] != true) {
        throw Exception(
          data is Map
              ? data['error'] ?? 'Payment submission failed'
              : 'Invalid response',
        );
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(_en
                ? 'Transfer details submitted successfully.'
                : 'تم إرسال بيانات التحويل بنجاح.')),
      );
      widget.onSubmitted();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _en ? 'Confirm your bank transfer' : 'تأكيد التحويل البنكي',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _reference,
            decoration: InputDecoration(
              labelText: _en ? 'Transfer reference *' : 'مرجع التحويل *',
              border: const OutlineInputBorder(),
            ),
            validator: (v) => (v ?? '').trim().isEmpty
                ? (_en ? 'Required field' : 'هذا الحقل إجباري')
                : null,
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _note,
            maxLines: 2,
            decoration: InputDecoration(
              labelText:
                  _en ? 'Transfer note (optional)' : 'ملاحظة التحويل (اختياري)',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          TextFormField(
            controller: _proof,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: _en
                  ? 'Proof HTTPS link (optional)'
                  : 'رابط إثبات HTTPS (اختياري)',
              border: const OutlineInputBorder(),
            ),
            validator: (v) {
              final value = (v ?? '').trim();
              if (value.isEmpty) return null;
              final uri = Uri.tryParse(value);
              if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
                return _en
                    ? 'Enter a valid HTTPS link'
                    : 'أدخل رابط HTTPS صحيحاً';
              }
              return null;
            },
          ),
          const SizedBox(height: 10),
          ElevatedButton(
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(
                    _en ? 'Submit transfer details' : 'إرسال بيانات التحويل'),
          ),
        ],
      ),
    );
  }
}

class AdvertiserRequestForm extends StatefulWidget {
  final FirebaseAuth auth;

  const AdvertiserRequestForm({super.key, required this.auth});

  @override
  State<AdvertiserRequestForm> createState() => _AdvertiserRequestFormState();
}

class _AdvertiserRequestFormState extends State<AdvertiserRequestForm> {
  static const String api =
      'https://golden-louage-api-v542.dkhilislimhedi.workers.dev';

  final _form = GlobalKey<FormState>();
  final _title = TextEditingController();
  final _description = TextEditingController();
  final _media = TextEditingController();
  final _campaign = TextEditingController(text: '30');
  final _display = TextEditingController(text: '10');

  String _campaignUnit = 'days';
  String _displayUnit = 'seconds';
  String _mediaType = 'image';
  bool _busy = false;

  bool get _en => appLocale.value.languageCode == 'en';

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    _media.dispose();
    _campaign.dispose();
    _display.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;

    setState(() => _busy = true);
    try {
      final user = widget.auth.currentUser;
      if (user == null) throw Exception('Login required');

      final token = await user.getIdToken(true);
      final response = await http
          .post(
            Uri.parse('$api/advertisers/requests'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({
              'title': _title.text.trim(),
              'description': _description.text.trim(),
              'mediaUrl': _media.text.trim(),
              'mediaType': _mediaType,
              'campaignDuration':
                  _campaignUnit == 'permanent' ? 0 : int.parse(_campaign.text),
              'campaignUnit': _campaignUnit,
              'displayDuration': int.parse(_display.text),
              'displayUnit': _displayUnit,
            }),
          )
          .timeout(const Duration(seconds: 25));

      final data = jsonDecode(response.body);
      if (response.statusCode < 200 ||
          response.statusCode >= 300 ||
          data is! Map ||
          data['success'] != true) {
        throw Exception(data is Map
            ? data['error'] ?? 'Request failed'
            : 'Invalid response');
      }

      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final permanent = _campaignUnit == 'permanent';

    return Scaffold(
      appBar: AppBar(
        title: Text(_en
            ? 'New advertising request'
            : '\u0637\u0644\u0628 \u0625\u0634\u0647\u0627\u0631 \u062c\u062f\u064a\u062f'),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: _title,
              decoration: InputDecoration(
                  labelText: _en
                      ? 'Ad title'
                      : '\u0639\u0646\u0648\u0627\u0646 \u0627\u0644\u0625\u0639\u0644\u0627\u0646'),
              validator: (v) => v == null || v.trim().isEmpty
                  ? (_en
                      ? 'Required'
                      : '\u062d\u0642\u0644 \u0625\u062c\u0628\u0627\u0631\u064a')
                  : null,
            ),
            TextFormField(
              controller: _description,
              maxLines: 3,
              validator: (v) {
                if ((v ?? '').trim().isEmpty && _media.text.trim().isEmpty) {
                  return _en
                      ? 'Enter a description or HTTPS media link'
                      : 'أدخل وصفاً أو رابطاً للإعلان';
                }
                return null;
              },
              decoration: InputDecoration(
                  labelText: _en
                      ? 'Description'
                      : '\u0648\u0635\u0641 \u0627\u0644\u0625\u0639\u0644\u0627\u0646'),
            ),
            TextFormField(
              controller: _media,
              validator: (v) {
                final url = (v ?? '').trim();
                if (url.isEmpty) return null;
                final uri = Uri.tryParse(url);
                if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
                  return _en
                      ? 'Enter a valid HTTPS link'
                      : 'أدخل رابط HTTPS صحيحاً';
                }
                return null;
              },
              decoration: InputDecoration(
                labelText: _mediaType == 'image'
                    ? (_en
                        ? 'Image HTTPS link (optional)'
                        : 'رابط الصورة HTTPS (اختياري)')
                    : (_en
                        ? 'Video HTTPS link (optional)'
                        : 'رابط الفيديو HTTPS (اختياري)'),
                helperText: _mediaType == 'image'
                    ? (_en
                        ? 'Direct image link, such as JPG, JPEG, PNG or WEBP'
                        : 'ضع رابط صورة مباشر، مثل JPG أو JPEG أو PNG أو WEBP')
                    : (_en
                        ? 'Direct video link, such as MP4, WEBM or MOV'
                        : 'ضع رابط فيديو مباشر، مثل MP4 أو WEBM أو MOV'),
              ),
            ),
            DropdownButtonFormField<String>(
              initialValue: _mediaType,
              decoration: InputDecoration(
                  labelText: _en
                      ? 'Media type'
                      : '\u0646\u0648\u0639 \u0627\u0644\u0648\u0633\u064a\u0637'),
              items: [
                DropdownMenuItem(
                    value: 'image',
                    child: Text(_en ? 'Image' : '\u0635\u0648\u0631\u0629')),
                DropdownMenuItem(
                    value: 'video',
                    child:
                        Text(_en ? 'Video' : '\u0641\u064a\u062f\u064a\u0648')),
              ],
              onChanged: (v) => setState(() => _mediaType = v!),
            ),
            DropdownButtonFormField<String>(
              initialValue: _campaignUnit,
              decoration: InputDecoration(
                  labelText: _en
                      ? 'Campaign duration'
                      : '\u0645\u062f\u0629 \u0627\u0644\u062d\u0645\u0644\u0629'),
              items: [
                DropdownMenuItem(
                    value: 'days',
                    child: Text(_en ? 'Days' : '\u0623\u064a\u0627\u0645')),
                DropdownMenuItem(
                    value: 'months',
                    child: Text(_en ? 'Months' : '\u0623\u0634\u0647\u0631')),
                DropdownMenuItem(
                    value: 'permanent',
                    child:
                        Text(_en ? 'Permanent' : '\u062f\u0627\u0626\u0645')),
              ],
              onChanged: (v) => setState(() => _campaignUnit = v!),
            ),
            if (!permanent)
              TextFormField(
                controller: _campaign,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                    labelText: _en
                        ? 'Duration amount'
                        : '\u0639\u062f\u062f \u0627\u0644\u0645\u062f\u0629'),
                validator: (v) {
                  final n = int.tryParse(v ?? '');
                  return n == null || n < 1 || n > 365
                      ? (_en
                          ? 'Enter 1 to 365'
                          : '\u0623\u062f\u062e\u0644 \u0631\u0642\u0645\u0627\u064b \u0645\u0646 1 \u0625\u0644\u0649 365')
                      : null;
                },
              ),
            DropdownButtonFormField<String>(
              initialValue: _displayUnit,
              decoration: InputDecoration(
                  labelText: _en
                      ? 'Display duration unit'
                      : '\u0648\u062d\u062f\u0629 \u0645\u062f\u0629 \u0627\u0644\u0638\u0647\u0648\u0631'),
              items: [
                DropdownMenuItem(
                    value: 'seconds',
                    child: Text(
                        _en ? 'Seconds' : '\u062b\u0648\u0627\u0646\u064a')),
                DropdownMenuItem(
                    value: 'minutes',
                    child: Text(
                        _en ? 'Minutes' : '\u062f\u0642\u0627\u0626\u0642')),
              ],
              onChanged: (v) => setState(() => _displayUnit = v!),
            ),
            TextFormField(
              controller: _display,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                  labelText: _en
                      ? 'Display duration (required)'
                      : '\u0645\u062f\u0629 \u0627\u0644\u0638\u0647\u0648\u0631 (\u0625\u062c\u0628\u0627\u0631\u064a\u0629)'),
              validator: (v) {
                final n = int.tryParse(v ?? '');
                return n == null || n < 1 || n > 3600
                    ? (_en
                        ? 'Enter 1 to 3600'
                        : '\u0623\u062f\u062e\u0644 \u0631\u0642\u0645\u0627\u064b \u0645\u0646 1 \u0625\u0644\u0649 3600')
                    : null;
              },
            ),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const CircularProgressIndicator()
                  : Text(_en
                      ? 'Submit request'
                      : '\u0625\u0631\u0633\u0627\u0644 \u0627\u0644\u0637\u0644\u0628'),
            ),
          ],
        ),
      ),
    );
  }
}
