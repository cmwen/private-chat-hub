import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:private_chat_hub/models/message.dart';
import 'package:private_chat_hub/services/llm_service.dart';

/// LLM service for OpenAI-compatible API gateways
///
/// Supports:
/// - OpenAI API directly (api.openai.com)
/// - LiteLLM (proxy for multiple providers)
/// - OpenRouter (unified API for many LLMs)
/// - Any OpenAI-compatible endpoint
///
/// This enables using cloud-based LLMs like GPT-4, Claude (via gateway),
/// Gemini (via gateway), and many others through a unified interface.
class GatewayLLMService implements LLMService {
  final String apiKey;
  final String baseUrl;
  final String? organization;
  final http.Client _client;

  String? _currentModelId;

  GatewayLLMService({
    required this.apiKey,
    String? baseUrl,
    this.organization,
    http.Client? client,
  }) : baseUrl = baseUrl ?? 'https://api.openai.com/v1',
       _client = client ?? http.Client();

  @override
  String? get currentModelId => _currentModelId;

  @override
  bool isModelLoaded(String modelId) => _currentModelId == modelId;

  @override
  Future<bool> isAvailable() async {
    try {
      final response = await _client
          .get(Uri.parse('$baseUrl/models'), headers: _buildHeaders())
          .timeout(const Duration(seconds: 10));

      return response.statusCode == 200;
    } catch (e) {
      _log('Gateway not available: $e');
      return false;
    }
  }

  @override
  Future<List<ModelInfo>> getAvailableModels() async {
    try {
      final response = await _client.get(
        Uri.parse('$baseUrl/models'),
        headers: _buildHeaders(),
      );

      if (response.statusCode != 200) {
        throw Exception('Failed to fetch models: ${response.statusCode}');
      }

      final jsonData = jsonDecode(response.body) as Map<String, dynamic>;
      final models = (jsonData['data'] as List).cast<Map<String, dynamic>>();

      return models.map((model) {
        final id = model['id'] as String;
        return ModelInfo(
          id: id,
          name: id,
          description: _getModelDescription(id),
          sizeBytes: 0, // Gateway models don't expose size
          isDownloaded: true, // Always "available" via API
          capabilities: _getModelCapabilities(id),
        );
      }).toList();
    } catch (e) {
      _log('Failed to get models: $e');
      return [];
    }
  }

  @override
  Future<void> loadModel(String modelId) async {
    _currentModelId = modelId;
    _log('Model set to: $modelId');
  }

  @override
  Future<void> unloadModel() async {
    _currentModelId = null;
  }

  @override
  Stream<String> generateResponse({
    required String prompt,
    required String modelId,
    List<Message>? conversationHistory,
    String? systemPrompt,
    double temperature = 0.7,
    int? maxTokens,
  }) async* {
    _currentModelId = modelId;

    // Build messages in OpenAI format
    final messages = <Map<String, dynamic>>[];

    if (systemPrompt != null && systemPrompt.isNotEmpty) {
      messages.add({'role': 'system', 'content': systemPrompt});
    }

    if (conversationHistory != null) {
      for (final message in conversationHistory) {
        final content = <dynamic>[];

        // Add text
        content.add({'type': 'text', 'text': message.text});

        // Add images if present (for vision models)
        if (message.hasImages) {
          for (final image in message.images) {
            content.add({
              'type': 'image_url',
              'image_url': {
                'url': 'data:image/jpeg;base64,${base64Encode(image.data)}',
              },
            });
          }
        }

        messages.add({
          'role': message.isMe ? 'user' : 'assistant',
          'content': content.length == 1 ? content[0]['text'] : content,
        });
      }
    }

    messages.add({'role': 'user', 'content': prompt});

    final requestBody = {
      'model': modelId,
      'messages': messages,
      'temperature': temperature,
      'stream': true,
      if (maxTokens != null) 'max_tokens': maxTokens,
    };

    _log('Generating response with ${messages.length} messages');

    try {
      final request =
          http.Request('POST', Uri.parse('$baseUrl/chat/completions'))
            ..headers.addAll(_buildHeaders())
            ..body = jsonEncode(requestBody);

      final response = await _client.send(request);

      if (response.statusCode != 200) {
        final errorBody = await response.stream.bytesToString();
        throw Exception('API error ${response.statusCode}: $errorBody');
      }

      await for (final chunk in response.stream.transform(utf8.decoder)) {
        final lines = chunk.split('\n');
        for (final line in lines) {
          if (line.startsWith('data: ')) {
            final data = line.substring(6).trim();
            if (data == '[DONE]') continue;
            if (data.isEmpty) continue;

            try {
              final json = jsonDecode(data) as Map<String, dynamic>;
              final choices = json['choices'] as List;
              if (choices.isNotEmpty) {
                final delta = choices[0]['delta'] as Map<String, dynamic>?;
                if (delta != null) {
                  final content = delta['content'] as String?;
                  if (content != null && content.isNotEmpty) {
                    yield content;
                  }
                }
              }
            } catch (e) {
              _log('Failed to parse SSE chunk: $e');
            }
          }
        }
      }
    } catch (e) {
      _log('Generation error: $e');
      rethrow;
    }
  }

  Map<String, String> _buildHeaders() {
    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $apiKey',
      if (organization != null) 'OpenAI-Organization': organization!,
    };
  }

  String _getModelDescription(String modelId) {
    final id = modelId.toLowerCase();

    if (id.contains('gpt-4o')) {
      return 'GPT-4 Omni - Latest multimodal model with vision';
    } else if (id.contains('gpt-4-turbo')) {
      return 'GPT-4 Turbo - Fast and capable, up to 128K context';
    } else if (id.contains('gpt-4')) {
      return 'GPT-4 - Most capable model for complex tasks';
    } else if (id.contains('gpt-3.5-turbo')) {
      return 'GPT-3.5 Turbo - Fast and cost-effective';
    } else if (id.contains('claude-3-opus')) {
      return 'Claude 3 Opus - Most capable Claude model';
    } else if (id.contains('claude-3-sonnet')) {
      return 'Claude 3 Sonnet - Balanced performance and speed';
    } else if (id.contains('claude-3-haiku')) {
      return 'Claude 3 Haiku - Fast and efficient';
    } else if (id.contains('claude')) {
      return 'Anthropic Claude - Excellent reasoning';
    } else if (id.contains('gemini-pro')) {
      return 'Gemini Pro - Google\'s multimodal AI';
    } else if (id.contains('gemini')) {
      return 'Google Gemini - Fast and efficient';
    }

    return 'AI model via gateway';
  }

  List<String> _getModelCapabilities(String modelId) {
    final id = modelId.toLowerCase();
    final caps = <String>['text'];

    // Vision support
    if (id.contains('vision') ||
        id.contains('gpt-4o') ||
        id.contains('gpt-4-turbo') ||
        id.contains('claude-3') ||
        id.contains('gemini-pro-vision')) {
      caps.add('vision');
    }

    // Tool calling support
    if (id.contains('gpt-4') ||
        id.contains('gpt-3.5-turbo') ||
        id.contains('claude-3') ||
        id.contains('gemini')) {
      caps.add('tools');
    }

    return caps;
  }

  @override
  Future<void> dispose() async {
    _client.close();
    _currentModelId = null;
  }

  void _log(String message) {
    // ignore: avoid_print
    print('[GatewayLLMService] $message');
  }
}
