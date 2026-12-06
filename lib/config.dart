// Settings you will change while building.

// true  = demo mode with fake data (no server needed).
// false = talk to your Laravel API.
const bool useMock = false;

// Android emulator reaches your PC at 10.0.2.2.
// On a real phone use your PC's IP address, e.g. http://192.168.1.5:8000/api
const String apiBaseUrl = 'https://tank-wagon-outnumber.ngrok-free.dev/api';

// Must match the app id you get from: flutter create --org ph.tabuk tabuk_resq
const String appPackage = 'ph.tabuk.tabuk_resq';

// Put the CDRMMO hotline here. The "Call hotline" button is hidden while this is empty.
const String hotlineNumber = '';

/// App name shown in the app bar and on the login screen.
const String appName = 'TABUK RESQ';

/// How often the Track screen polls for status updates.
const trackRefreshInterval = Duration(seconds: 5);
