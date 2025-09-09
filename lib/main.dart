import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_performance/firebase_performance.dart';
import 'package:firebase_performance_dio/firebase_performance_dio.dart';
import 'package:firebase_performance_example/firebase_options.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:pretty_dio_logger/pretty_dio_logger.dart';
import 'dart:math';

// Main application entry point
void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Firebase
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);

  // Enable performance collection
  await FirebasePerformance.instance.setPerformanceCollectionEnabled(true);

  runApp(MyApp());
}

class MyApp extends StatelessWidget {
  final PerformanceRouteObserver routeObserver = PerformanceRouteObserver();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Firebase Performance Complete Demo',
      navigatorObservers: [routeObserver],
      home: PerformanceHomePage(),
      routes: {
        '/details': (context) => DetailScreen(),
        '/heavy': (context) => HeavyRenderingScreen(),
      },
      theme: ThemeData(
        primarySwatch: Colors.blue,
        visualDensity: VisualDensity.adaptivePlatformDensity,
      ),
    );
  }
}

// =============================================================================
// 1. NETWORK REQUESTS TRACKING
// =============================================================================

class NetworkService {
  static NetworkService? _instance;
  static NetworkService get instance => _instance ??= NetworkService._();

  late final Dio _dio;
  late final Connectivity _connectivity;

  NetworkService._() {
    _connectivity = Connectivity();
    _setupDio();
  }

  void _setupDio() {
    _dio = Dio(
      BaseOptions(
        baseUrl: 'https://jsonplaceholder.typicode.com',
        connectTimeout: Duration(seconds: 10),
        receiveTimeout: Duration(seconds: 10),
        sendTimeout: Duration(seconds: 10),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    // 🌐 AUTOMATIC NETWORK TRACKING with PerformanceDioInterceptor
    _dio.interceptors.add(DioFirebasePerformanceInterceptor());

    if (kDebugMode) {
      _dio.interceptors.add(
        PrettyDioLogger(
          requestHeader: true,
          requestBody: true,
          responseBody: true,
          responseHeader: false,
          error: true,
          compact: true,
        ),
      );
    }

    _dio.interceptors.add(ReliabilityInterceptor());
  }

  // 🌐 MANUAL NETWORK TRACKING with HttpMetric (Alternative approach)
  Future<ApiResponse<List<Post>>> getPostsWithManualTracking() async {
    // Create manual HTTP metric
    final HttpMetric httpMetric = FirebasePerformance.instance.newHttpMetric(
      'https://jsonplaceholder.typicode.com/posts',
      HttpMethod.Get,
    );

    await httpMetric.start();

    try {
      // Add custom attributes to network request
      httpMetric.putAttribute('api_version', 'v2');
      httpMetric.putAttribute('user_type', 'premium');
      httpMetric.putAttribute('cache_enabled', 'false');

      // Set request payload size (0 for GET)
      httpMetric.requestPayloadSize = 0;

      final response = await _dio.get('/posts');

      // Set response details
      httpMetric.responseContentType = 'application/json';
      httpMetric.responsePayloadSize = response.data.toString().length;
      httpMetric.httpResponseCode = response.statusCode!;

      final posts = (response.data as List)
          .map((json) => Post.fromJson(json))
          .toList();

      return ApiResponse.success(posts);
    } on DioException catch (e) {
      httpMetric.httpResponseCode = e.response?.statusCode ?? 0;
      return ApiResponse.error(_handleDioError(e));
    } finally {
      // Always stop the HTTP metric
      await httpMetric.stop();
    }
  }

  // 🌐 AUTOMATIC NETWORK TRACKING with Dio Interceptor
  Future<ApiResponse<List<Post>>> getPosts() async {
    try {
      final response = await _dio.get('/posts');
      final posts = (response.data as List)
          .map((json) => Post.fromJson(json))
          .toList();
      return ApiResponse.success(posts);
    } on DioException catch (e) {
      return ApiResponse.error(_handleDioError(e));
    }
  }

  // 🌐 POST request with automatic tracking
  Future<ApiResponse<Post>> createPost(CreatePostRequest request) async {
    try {
      final response = await _dio.post('/posts', data: request.toJson());
      final post = Post.fromJson(response.data);
      return ApiResponse.success(post);
    } on DioException catch (e) {
      return ApiResponse.error(_handleDioError(e));
    }
  }

  // 🌐 Multiple network requests in sequence
  Future<ApiResponse<UserProfile>> getUserProfile(int userId) async {
    try {
      // These will all be tracked automatically
      final userResponse = await _dio.get('/users/$userId');
      final postsResponse = await _dio.get('/posts?userId=$userId');
      final albumsResponse = await _dio.get('/albums?userId=$userId');

      final profile = UserProfile(
        user: User.fromJson(userResponse.data),
        posts: (postsResponse.data as List)
            .map((json) => Post.fromJson(json))
            .toList(),
        albumCount: (albumsResponse.data as List).length,
      );

      return ApiResponse.success(profile);
    } on DioException catch (e) {
      return ApiResponse.error(_handleDioError(e));
    }
  }

  String _handleDioError(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
        return 'Connection timeout';
      case DioExceptionType.sendTimeout:
        return 'Send timeout';
      case DioExceptionType.receiveTimeout:
        return 'Receive timeout';
      case DioExceptionType.badResponse:
        return 'Server error: ${error.response?.statusCode}';
      case DioExceptionType.cancel:
        return 'Request cancelled';
      case DioExceptionType.connectionError:
        return 'Connection error';
      default:
        return 'Network error occurred';
    }
  }
}

// =============================================================================
// 2. CUSTOM TRACES
// =============================================================================

class CustomTraceService {
  static CustomTraceService? _instance;
  static CustomTraceService get instance =>
      _instance ??= CustomTraceService._();

  CustomTraceService._();

  // 🎯 USER LOGIN TRACE
  Future<bool> performUserLogin(String email, String password) async {
    final Trace loginTrace = FirebasePerformance.instance.newTrace(
      'user_login',
    );

    await loginTrace.start();

    try {
      // Add attributes for analysis
      loginTrace.putAttribute('login_method', 'email_password');
      loginTrace.putAttribute('email_domain', email.split('@').last);
      loginTrace.putAttribute('password_length', password.length.toString());

      // Simulate authentication steps
      await _validateCredentials(email, password);
      await _fetchUserData();
      await _setupUserSession();

      // Track successful login
      loginTrace.incrementMetric('successful_logins', 5);
      loginTrace.putAttribute('login_result', 'success');

      return true;
    } catch (e) {
      // Track failed login
      loginTrace.incrementMetric('failed_logins', 1);
      loginTrace.putAttribute('login_result', 'failure');
      loginTrace.putAttribute('error_type', e.runtimeType.toString());

      return false;
    } finally {
      await loginTrace.stop();
    }
  }

  // 🎯 DATABASE OPERATION TRACE
  Future<List<String>> performDatabaseQuery(String query) async {
    final Trace dbTrace = FirebasePerformance.instance.newTrace(
      'database_query',
    );

    await dbTrace.start();

    try {
      dbTrace.putAttribute('query_type', _getQueryType(query));
      dbTrace.putAttribute('query_length', query.length.toString());

      // Simulate database operations
      final results = await _executeDatabaseQuery(query);

      dbTrace.putAttribute('result_count', results.length.toString());
      dbTrace.incrementMetric('successful_queries', 1);

      return results;
    } catch (e) {
      dbTrace.incrementMetric('failed_queries', 1);
      dbTrace.putAttribute('error_message', e.toString());
      rethrow;
    } finally {
      await dbTrace.stop();
    }
  }

  // 🎯 IMAGE PROCESSING TRACE
  Future<String> processImage(
    String imagePath, {
    bool applyFilters = false,
  }) async {
    final Trace imageTrace = FirebasePerformance.instance.newTrace(
      'image_processing',
    );

    await imageTrace.start();

    try {
      imageTrace.putAttribute('has_filters', applyFilters.toString());
      imageTrace.putAttribute('image_format', imagePath.split('.').last);

      // Simulate image processing steps
      await _loadImage(imagePath);
      if (applyFilters) {
        await _applyFilters();
        imageTrace.incrementMetric('filters_applied', 1);
      }
      final processedPath = await _saveProcessedImage();

      imageTrace.incrementMetric('images_processed', 1);
      imageTrace.putAttribute('processing_result', 'success');

      return processedPath;
    } catch (e) {
      imageTrace.incrementMetric('processing_failures', 1);
      imageTrace.putAttribute('processing_result', 'failure');
      rethrow;
    } finally {
      await imageTrace.stop();
    }
  }

  // 🎯 BUSINESS LOGIC TRACE
  Future<OrderResult> processOrder(Order order) async {
    final Trace orderTrace = FirebasePerformance.instance.newTrace(
      'order_processing',
    );

    await orderTrace.start();

    try {
      orderTrace.putAttribute('order_type', order.type);
      orderTrace.putAttribute('item_count', order.items.length.toString());
      orderTrace.putAttribute(
        'total_amount',
        order.totalAmount.toStringAsFixed(2),
      );
      orderTrace.putAttribute('payment_method', order.paymentMethod);

      // Process order steps
      await _validateOrder(order);
      await _processPayment(order);
      await _updateInventory(order);
      await _generateReceipt(order);

      orderTrace.incrementMetric('orders_processed', 1);
      orderTrace.incrementMetric(
        'revenue_generated',
        (order.totalAmount * 100).toInt(),
      ); // in cents

      return OrderResult.success('Order processed successfully');
    } catch (e) {
      orderTrace.incrementMetric('order_failures', 1);
      orderTrace.putAttribute('failure_reason', e.toString());
      return OrderResult.failure(e.toString());
    } finally {
      await orderTrace.stop();
    }
  }

  // Helper methods for simulation
  Future<void> _validateCredentials(String email, String password) async {
    await Future.delayed(Duration(milliseconds: 200));
    if (password.length < 6) throw Exception('Invalid password');
  }

  Future<void> _fetchUserData() async {
    await Future.delayed(Duration(milliseconds: 300));
  }

  Future<void> _setupUserSession() async {
    await Future.delayed(Duration(milliseconds: 100));
  }

  String _getQueryType(String query) {
    if (query.toLowerCase().startsWith('select')) return 'SELECT';
    if (query.toLowerCase().startsWith('insert')) return 'INSERT';
    if (query.toLowerCase().startsWith('update')) return 'UPDATE';
    if (query.toLowerCase().startsWith('delete')) return 'DELETE';
    return 'OTHER';
  }

  Future<List<String>> _executeDatabaseQuery(String query) async {
    await Future.delayed(Duration(milliseconds: 500));
    return ['result1', 'result2', 'result3'];
  }

  Future<void> _loadImage(String path) async {
    await Future.delayed(Duration(milliseconds: 200));
  }

  Future<void> _applyFilters() async {
    await Future.delayed(Duration(milliseconds: 800));
  }

  Future<String> _saveProcessedImage() async {
    await Future.delayed(Duration(milliseconds: 300));
    return 'processed_image.jpg';
  }

  Future<void> _validateOrder(Order order) async {
    await Future.delayed(Duration(milliseconds: 100));
  }

  Future<void> _processPayment(Order order) async {
    await Future.delayed(Duration(milliseconds: 500));
  }

  Future<void> _updateInventory(Order order) async {
    await Future.delayed(Duration(milliseconds: 200));
  }

  Future<void> _generateReceipt(Order order) async {
    await Future.delayed(Duration(milliseconds: 150));
  }
}

// =============================================================================
// 3. SCREEN RENDERING TRACES
// =============================================================================

class ScreenRenderingService {
  static ScreenRenderingService? _instance;
  static ScreenRenderingService get instance =>
      _instance ??= ScreenRenderingService._();

  ScreenRenderingService._();

  // 🖥️ SCREEN LOAD TRACE
  Future<void> measureScreenLoad(
    String screenName,
    Future<void> Function() loadOperation,
  ) async {
    final Trace screenTrace = FirebasePerformance.instance.newTrace(
      'screen_load_$screenName',
    );

    await screenTrace.start();

    try {
      screenTrace.putAttribute('screen_name', screenName);
      screenTrace.putAttribute(
        'load_timestamp',
        DateTime.now().millisecondsSinceEpoch.toString(),
      );

      await loadOperation();

      screenTrace.incrementMetric('successful_screen_loads', 1);
      screenTrace.putAttribute('load_result', 'success');
    } catch (e) {
      screenTrace.incrementMetric('failed_screen_loads', 1);
      screenTrace.putAttribute('load_result', 'failure');
      screenTrace.putAttribute('error', e.toString());
      rethrow;
    } finally {
      await screenTrace.stop();
    }
  }

  // 🖥️ WIDGET BUILDING TRACE
  Future<Widget> measureWidgetBuild(
    String widgetName,
    Future<Widget> Function() buildOperation,
  ) async {
    final Trace buildTrace = FirebasePerformance.instance.newTrace(
      'widget_build_$widgetName',
    );

    await buildTrace.start();

    try {
      buildTrace.putAttribute('widget_name', widgetName);
      buildTrace.putAttribute(
        'build_timestamp',
        DateTime.now().millisecondsSinceEpoch.toString(),
      );

      final widget = await buildOperation();

      buildTrace.incrementMetric('widgets_built', 1);
      buildTrace.putAttribute('build_result', 'success');

      return widget;
    } catch (e) {
      buildTrace.incrementMetric('build_failures', 1);
      buildTrace.putAttribute('build_result', 'failure');
      rethrow;
    } finally {
      await buildTrace.stop();
    }
  }

  // 🖥️ ANIMATION PERFORMANCE TRACE
  Future<void> measureAnimation(String animationName, Duration duration) async {
    final Trace animTrace = FirebasePerformance.instance.newTrace(
      'animation_$animationName',
    );

    await animTrace.start();

    try {
      animTrace.putAttribute('animation_name', animationName);
      animTrace.putAttribute('duration_ms', duration.inMilliseconds.toString());

      // Simulate animation
      await Future.delayed(duration);

      animTrace.incrementMetric('animations_completed', 1);
    } finally {
      await animTrace.stop();
    }
  }
}

// Route Observer for automatic screen tracking
class PerformanceRouteObserver extends RouteObserver<PageRoute<dynamic>> {
  final Map<String, Trace> _traces = {};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route is PageRoute) {
      _startScreenTrace(route);
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    if (newRoute is PageRoute) {
      _startScreenTrace(newRoute);
    }
    if (oldRoute is PageRoute) {
      _stopScreenTrace(oldRoute);
    }
  }

  void _startScreenTrace(PageRoute<dynamic> route) {
    final String routeName =
        route.settings.name ?? route.runtimeType.toString();
    final String traceName =
        'screen_rendering_${routeName.toLowerCase().replaceAll(' ', '_')}';

    final Trace trace = FirebasePerformance.instance.newTrace(traceName);
    trace.start();

    // Add screen rendering attributes
    trace.putAttribute('screen_name', routeName);
    trace.putAttribute('route_type', route.runtimeType.toString());
    trace.putAttribute(
      'navigation_time',
      DateTime.now().millisecondsSinceEpoch.toString(),
    );

    _traces[routeName] = trace;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    if (route is PageRoute) {
      _stopScreenTrace(route);
    }
  }

  void _stopScreenTrace(PageRoute<dynamic> route) {
    final String routeName =
        route.settings.name ?? route.runtimeType.toString();
    if (_traces.containsKey(routeName)) {
      _traces[routeName]?.stop();
      _traces.remove(routeName);
    }
  }
}

// =============================================================================
// DATA MODELS
// =============================================================================

class Post {
  final int id;
  final int userId;
  final String title;
  final String body;

  Post({
    required this.id,
    required this.userId,
    required this.title,
    required this.body,
  });

  factory Post.fromJson(Map<String, dynamic> json) {
    return Post(
      id: json['id'] ?? 0,
      userId: json['userId'] ?? 0,
      title: json['title'] ?? '',
      body: json['body'] ?? '',
    );
  }
}

class User {
  final int id;
  final String name;
  final String email;

  User({required this.id, required this.name, required this.email});

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: json['id'] ?? 0,
      name: json['name'] ?? '',
      email: json['email'] ?? '',
    );
  }
}

class UserProfile {
  final User user;
  final List<Post> posts;
  final int albumCount;

  UserProfile({
    required this.user,
    required this.posts,
    required this.albumCount,
  });
}

class CreatePostRequest {
  final String title;
  final String body;
  final int userId;

  CreatePostRequest({
    required this.title,
    required this.body,
    required this.userId,
  });

  Map<String, dynamic> toJson() => {
    'title': title,
    'body': body,
    'userId': userId,
  };
}

class Order {
  final String type;
  final List<String> items;
  final double totalAmount;
  final String paymentMethod;

  Order({
    required this.type,
    required this.items,
    required this.totalAmount,
    required this.paymentMethod,
  });
}

class OrderResult {
  final bool success;
  final String message;

  OrderResult.success(this.message) : success = true;
  OrderResult.failure(this.message) : success = false;
}

class ApiResponse<T> {
  final T? data;
  final String? error;
  final bool isSuccess;

  ApiResponse.success(this.data) : error = null, isSuccess = true;
  ApiResponse.error(this.error) : data = null, isSuccess = false;
}

// =============================================================================
// RELIABILITY INTERCEPTOR
// =============================================================================

class ReliabilityInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra['request_start_time'] = DateTime.now().millisecondsSinceEpoch;
    options.extra['retry_count'] = options.extra['retry_count'] ?? 0;
    super.onRequest(options, handler);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final startTime =
        response.requestOptions.extra['request_start_time'] as int?;
    if (startTime != null) {
      final duration = DateTime.now().millisecondsSinceEpoch - startTime;
      debugPrint('Request duration: ${duration}ms');
    }
    super.onResponse(response, handler);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final retryCount = err.requestOptions.extra['retry_count'] as int;

    if (retryCount < 2 && _shouldRetry(err)) {
      err.requestOptions.extra['retry_count'] = retryCount + 1;

      final dio = Dio();
      dio.interceptors.add(DioFirebasePerformanceInterceptor());

      dio
          .fetch(err.requestOptions)
          .then(
            (response) => handler.resolve(response),
            onError: (error) => handler.next(error as DioException),
          );
      return;
    }

    super.onError(err, handler);
  }

  bool _shouldRetry(DioException error) {
    return error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        (error.type == DioExceptionType.badResponse &&
            error.response?.statusCode == 503);
  }
}

// =============================================================================
// UI SCREENS
// =============================================================================

class PerformanceHomePage extends StatefulWidget {
  @override
  _PerformanceHomePageState createState() => _PerformanceHomePageState();
}

class _PerformanceHomePageState extends State<PerformanceHomePage> {
  final NetworkService _networkService = NetworkService.instance;
  final CustomTraceService _customTrace = CustomTraceService.instance;
  final ScreenRenderingService _screenService = ScreenRenderingService.instance;

  List<Post> _posts = [];
  bool _isLoading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _measureScreenLoad();
  }

  Future<void> _measureScreenLoad() async {
    await _screenService.measureScreenLoad('home', () async {
      await _loadPosts();
      // Simulate additional loading operations
      await Future.delayed(Duration(milliseconds: 300));
    });
  }

  Future<void> _loadPosts() async {
    setState(() {
      _isLoading = true;
      _error = null;
    });

    final response = await _networkService.getPosts();

    setState(() {
      _isLoading = false;
      if (response.isSuccess) {
        _posts = response.data ?? [];
      } else {
        _error = response.error;
      }
    });
  }

  Future<void> _demonstrateCustomTraces() async {
    // Demonstrate login trace
    await _customTrace.performUserLogin('user@example.com', 'password123');

    // Demonstrate database trace
    await _customTrace.performDatabaseQuery(
      'SELECT * FROM users WHERE active = 1',
    );

    // Demonstrate image processing trace
    await _customTrace.processImage('sample_image.jpg', applyFilters: true);

    // Demonstrate order processing trace
    final order = Order(
      type: 'online',
      items: ['item1', 'item2'],
      totalAmount: 99.99,
      paymentMethod: 'credit_card',
    );
    await _customTrace.processOrder(order);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Custom traces completed! Check Firebase Console.'),
      ),
    );
  }

  Future<void> _demonstrateScreenRendering() async {
    // Navigate to a heavy rendering screen
    Navigator.pushNamed(context, '/heavy');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Firebase Performance Complete'),
        actions: [IconButton(icon: Icon(Icons.refresh), onPressed: _loadPosts)],
      ),
      body: Column(
        children: [
          _buildActionButtons(),
          Expanded(child: _buildContent()),
        ],
      ),
    );
  }

  Widget _buildActionButtons() {
    return Padding(
      padding: EdgeInsets.all(16.0),
      child: Column(
        children: [
          // Network Requests Section
          Text(
            '🌐 NETWORK REQUESTS',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: _loadPosts,
                  child: Text('Load Posts\n(Auto Tracking)'),
                ),
              ),
              SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  onPressed: () async {
                    await _networkService.getPostsWithManualTracking();
                  },
                  child: Text('Manual\nTracking'),
                ),
              ),
            ],
          ),
          SizedBox(height: 16),

          // Custom Traces Section
          Text(
            '🎯 CUSTOM TRACES',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: _demonstrateCustomTraces,
              child: Text('Run Custom Traces Demo'),
            ),
          ),
          SizedBox(height: 16),

          // Screen Rendering Section
          Text(
            '🖥️ SCREEN RENDERING',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: ElevatedButton(
                  onPressed: _demonstrateScreenRendering,
                  child: Text('Heavy Rendering\nScreen'),
                ),
              ),
              SizedBox(width: 8),
              Expanded(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.pushNamed(context, '/details');
                  },
                  child: Text('Detail Screen\n(Auto Tracked)'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    if (_isLoading) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: 16),
            Text('Loading posts...'),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.error, size: 64, color: Colors.red),
            SizedBox(height: 16),
            Text('Error: $_error'),
            SizedBox(height: 16),
            ElevatedButton(onPressed: _loadPosts, child: Text('Retry')),
          ],
        ),
      );
    }

    return ListView.builder(
      itemCount: _posts.length,
      padding: EdgeInsets.all(16),
      itemBuilder: (context, index) {
        final post = _posts[index];
        return Card(
          margin: EdgeInsets.only(bottom: 8),
          child: ListTile(
            title: Text(post.title),
            subtitle: Text(
              post.body,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: Text('User ${post.userId}'),
          ),
        );
      },
    );
  }
}

// Detail Screen for navigation tracking
class DetailScreen extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Detail Screen')),
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Text('This screen is automatically tracked!'),
            SizedBox(height: 16),
            ElevatedButton(
              onPressed: () => Navigator.pop(context),
              child: Text('Go Back'),
            ),
          ],
        ),
      ),
    );
  }
}

// Heavy Rendering Screen to demonstrate performance impact
class HeavyRenderingScreen extends StatefulWidget {
  @override
  _HeavyRenderingScreenState createState() => _HeavyRenderingScreenState();
}

class _HeavyRenderingScreenState extends State<HeavyRenderingScreen>
    with TickerProviderStateMixin {
  late AnimationController _controller;
  final ScreenRenderingService _screenService = ScreenRenderingService.instance;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: Duration(seconds: 2),
      vsync: this,
    )..repeat();

    _measureHeavyRendering();
  }

  Future<void> _measureHeavyRendering() async {
    await _screenService.measureScreenLoad('heavy_rendering', () async {
      // Simulate heavy loading
      await Future.delayed(Duration(milliseconds: 1000));
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('Heavy Rendering Screen')),
      body: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return Column(
            children: [
              Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'This screen demonstrates heavy rendering with many animated elements. '
                  'Firebase Performance will track frame drops and rendering issues.',
                  style: TextStyle(fontSize: 16),
                ),
              ),
              Expanded(
                child: GridView.builder(
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 4,
                    childAspectRatio: 1,
                  ),
                  itemCount: 100,
                  itemBuilder: (context, index) {
                    return Container(
                      margin: EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: Color.lerp(
                          Colors.blue,
                          Colors.red,
                          sin(_controller.value * 2 * pi + index * 0.1) * 0.5 +
                              0.5,
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Center(
                        child: Transform.rotate(
                          angle: _controller.value * 2 * pi + index * 0.1,
                          child: Icon(
                            Icons.star,
                            color: Colors.white,
                            size: 20,
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await _screenService.measureAnimation(
            'fab_rotation',
            Duration(milliseconds: 500),
          );
        },
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            return Transform.rotate(
              angle: _controller.value * 2 * pi,
              child: Icon(Icons.refresh),
            );
          },
        ),
      ),
    );
  }
}
