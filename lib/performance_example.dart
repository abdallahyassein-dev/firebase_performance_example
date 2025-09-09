import 'package:dio/dio.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_performance/firebase_performance.dart';
import 'package:firebase_performance_dio/firebase_performance_dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:pretty_dio_logger/pretty_dio_logger.dart';

// Main application entry point
void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Initialize Firebase
  await Firebase.initializeApp();

  // Enable performance collection (optional, can be controlled remotely)
  await FirebasePerformance.instance.setPerformanceCollectionEnabled(true);

  runApp(MyApp());
}

class MyApp extends StatelessWidget {
  final PerformanceRouteObserver routeObserver = PerformanceRouteObserver();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Firebase Performance + Dio Demo',
      navigatorObservers: [routeObserver],
      home: PerformanceHomePage(),
      theme: ThemeData(
        primarySwatch: Colors.blue,
        visualDensity: VisualDensity.adaptivePlatformDensity,
      ),
    );
  }
}

// Network Service with Dio and Firebase Performance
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

    // Add Firebase Performance Interceptor - THIS IS THE KEY PART
    _dio.interceptors.add(DioFirebasePerformanceInterceptor());

    // Add pretty logger for debugging (only in debug mode)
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

    // Add custom interceptor for additional reliability
    _dio.interceptors.add(ReliabilityInterceptor());
  }

  // GET request with custom trace
  Future<ApiResponse<List<Post>>> getPosts() async {
    final trace = FirebasePerformance.instance.newTrace('api_get_posts');

    try {
      await trace.start();
      trace.putAttribute('endpoint', '/posts');
      trace.putAttribute('method', 'GET');

      // Check connectivity first
      final connectivityResult = await _connectivity.checkConnectivity();
      trace.putAttribute('connectivity', connectivityResult.toString());

      if (connectivityResult == ConnectivityResult.none) {
        throw NetworkException('No internet connection');
      }

      final response = await _dio.get('/posts');

      trace.putAttribute('response_code', response.statusCode.toString());
      trace.incrementMetric('successful_requests', 1);

      final posts = (response.data as List)
          .map((json) => Post.fromJson(json))
          .toList();

      return ApiResponse.success(posts);
    } on DioException catch (e) {
      trace.putAttribute('error_type', 'dio_error');
      trace.putAttribute('error_message', e.message ?? 'Unknown error');
      trace.incrementMetric('failed_requests', 1);

      return ApiResponse.error(_handleDioError(e));
    } catch (e) {
      trace.putAttribute('error_type', 'general_error');
      trace.putAttribute('error_message', e.toString());
      trace.incrementMetric('failed_requests', 1);

      return ApiResponse.error('Unexpected error occurred');
    } finally {
      await trace.stop();
    }
  }

  // POST request with performance monitoring
  Future<ApiResponse<Post>> createPost(CreatePostRequest request) async {
    final trace = FirebasePerformance.instance.newTrace('api_create_post');

    try {
      await trace.start();
      trace.putAttribute('endpoint', '/posts');
      trace.putAttribute('method', 'POST');
      trace.putAttribute('has_title', request.title.isNotEmpty.toString());

      final response = await _dio.post('/posts', data: request.toJson());

      trace.putAttribute('response_code', response.statusCode.toString());
      trace.incrementMetric('posts_created', 1);

      final post = Post.fromJson(response.data);
      return ApiResponse.success(post);
    } on DioException catch (e) {
      trace.putAttribute('error_type', 'dio_error');
      trace.incrementMetric('creation_failures', 1);
      return ApiResponse.error(_handleDioError(e));
    } finally {
      await trace.stop();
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

// Custom interceptor for additional reliability features
class ReliabilityInterceptor extends Interceptor {
  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    // Add request timestamp
    options.extra['request_start_time'] = DateTime.now().millisecondsSinceEpoch;

    // Add retry count
    options.extra['retry_count'] = options.extra['retry_count'] ?? 0;

    super.onRequest(options, handler);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    // Calculate request duration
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
    // Simple retry logic for specific errors
    final retryCount = err.requestOptions.extra['retry_count'] as int;

    if (retryCount < 2 && _shouldRetry(err)) {
      err.requestOptions.extra['retry_count'] = retryCount + 1;

      // Create a new Dio instance to retry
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

// Data Models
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

class CreatePostRequest {
  final String title;
  final String body;
  final int userId;

  CreatePostRequest({
    required this.title,
    required this.body,
    required this.userId,
  });

  Map<String, dynamic> toJson() {
    return {'title': title, 'body': body, 'userId': userId};
  }
}

// Generic API Response wrapper
class ApiResponse<T> {
  final T? data;
  final String? error;
  final bool isSuccess;

  ApiResponse.success(this.data) : error = null, isSuccess = true;
  ApiResponse.error(this.error) : data = null, isSuccess = false;
}

// Custom Exception
class NetworkException implements Exception {
  final String message;
  NetworkException(this.message);

  @override
  String toString() => 'NetworkException: $message';
}

// Route Observer for automatic screen tracking
class PerformanceRouteObserver extends RouteObserver<PageRoute<dynamic>> {
  final Map<String, Trace> _traces = {};

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPush(route, previousRoute);
    if (route is PageRoute) {
      _startTrace(route);
    }
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
    if (newRoute is PageRoute) {
      _startTrace(newRoute);
    }
    if (oldRoute is PageRoute) {
      _stopTrace(oldRoute);
    }
  }

  void _startTrace(PageRoute<dynamic> route) {
    final String? name = route.settings.name ?? route.runtimeType.toString();
    final String traceName =
        'screen_${name!.toLowerCase().replaceAll(' ', '_')}';

    final Trace trace = FirebasePerformance.instance.newTrace(traceName);
    trace.start();
    trace.putAttribute('screen_name', name!);
    trace.putAttribute('route_type', route.runtimeType.toString());

    _traces[name] = trace;
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    super.didPop(route, previousRoute);
    if (route is PageRoute) {
      _stopTrace(route);
    }
  }

  void _stopTrace(PageRoute<dynamic> route) {
    final String? name = route.settings.name ?? route.runtimeType.toString();
    if (_traces.containsKey(name)) {
      _traces[name]?.stop();
      _traces.remove(name);
    }
  }
}

// Main UI Screen
class PerformanceHomePage extends StatefulWidget {
  @override
  _PerformanceHomePageState createState() => _PerformanceHomePageState();
}

class _PerformanceHomePageState extends State<PerformanceHomePage> {
  final NetworkService _networkService = NetworkService.instance;
  List<Post> _posts = [];
  bool _isLoading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _measureScreenLoad();
  }

  Future<void> _measureScreenLoad() async {
    final trace = FirebasePerformance.instance.newTrace('home_screen_load');
    await trace.start();

    try {
      trace.putAttribute('screen_type', 'home');
      trace.putAttribute('user_type', 'guest'); // Replace with actual user type

      // Simulate initial data loading
      await _loadPosts();

      trace.incrementMetric('successful_loads', 1);
    } catch (e) {
      trace.incrementMetric('failed_loads', 1);
      trace.putAttribute('error', e.toString());
    } finally {
      await trace.stop();
    }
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

  Future<void> _createPost() async {
    final request = CreatePostRequest(
      title: 'Test Post ${DateTime.now().millisecondsSinceEpoch}',
      body: 'This is a test post created from the app',
      userId: 1,
    );

    final response = await _networkService.createPost(request);

    if (response.isSuccess) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Post created successfully!')));
      _loadPosts(); // Refresh the list
    } else {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Error: ${response.error}')));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Firebase Performance + Dio'),
        actions: [IconButton(icon: Icon(Icons.refresh), onPressed: _loadPosts)],
      ),
      body: Column(
        children: [
          Padding(
            padding: EdgeInsets.all(16.0),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton(
                    onPressed: _loadPosts,
                    child: Text('Load Posts'),
                  ),
                ),
                SizedBox(width: 16),
                Expanded(
                  child: ElevatedButton(
                    onPressed: _createPost,
                    child: Text('Create Post'),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildContent()),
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
          margin: EdgeInsets.only(bottom: 16),
          child: Padding(
            padding: EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  post.title,
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                ),
                SizedBox(height: 8),
                Text(post.body),
                SizedBox(height: 8),
                Text(
                  'User ID: ${post.userId}',
                  style: TextStyle(color: Colors.grey[600], fontSize: 12),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
