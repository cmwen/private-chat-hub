import 'package:flutter/material.dart';

/// Types of LLM providers supported by the application
enum LLMProviderType {
  /// On-device inference using LiteRT-LM
  /// - Fully private, works offline
  /// - Limited model selection
  /// - Device resources constrained
  onDevice,

  /// Self-hosted Ollama server on LAN
  /// - 30+ models available
  /// - Requires local network
  /// - Full control over models and data
  ollama,

  /// OpenAI-compatible API gateway/proxy
  /// - LiteLLM, OpenRouter, or direct OpenAI
  /// - Powerful cloud models (GPT-4, Claude, etc.)
  /// - Requires API key & internet connection
  gateway,
}

extension LLMProviderTypeExtension on LLMProviderType {
  /// Display name for the provider type
  String get displayName {
    switch (this) {
      case LLMProviderType.onDevice:
        return 'On-Device';
      case LLMProviderType.ollama:
        return 'Ollama (LAN)';
      case LLMProviderType.gateway:
        return 'API Gateway';
    }
  }

  /// Description of the provider type
  String get description {
    switch (this) {
      case LLMProviderType.onDevice:
        return 'Run models directly on your device. Fully private, works offline.';
      case LLMProviderType.ollama:
        return 'Connect to your Ollama server on local network. Self-hosted AI.';
      case LLMProviderType.gateway:
        return 'Use OpenAI-compatible APIs. LiteLLM, OpenRouter, or direct providers.';
    }
  }

  /// Icon representing the provider type
  IconData get icon {
    switch (this) {
      case LLMProviderType.onDevice:
        return Icons.phone_android;
      case LLMProviderType.ollama:
        return Icons.dns;
      case LLMProviderType.gateway:
        return Icons.cloud_queue;
    }
  }

  /// Key features of the provider type
  List<String> get features {
    switch (this) {
      case LLMProviderType.onDevice:
        return ['Private', 'Offline', 'Free'];
      case LLMProviderType.ollama:
        return ['Self-hosted', '30+ models', 'Local'];
      case LLMProviderType.gateway:
        return ['Powerful', 'GPT-4', 'Streaming'];
    }
  }

  /// Whether this provider requires network connection
  bool get requiresConnection => this != LLMProviderType.onDevice;

  /// Whether this provider requires an API key
  bool get requiresApiKey => this == LLMProviderType.gateway;

  /// Whether this provider supports offline message queueing
  bool get supportsOfflineQueue => this != LLMProviderType.gateway;
}

/// Configuration for a specific provider instance
///
/// A user can have multiple instances of the same provider type
/// (e.g., multiple Ollama servers, multiple API gateways)
class LLMProviderConfig {
  final String id;
  final LLMProviderType type;
  final String name; // User-given name (e.g., "Home Server", "OpenRouter")
  final bool isActive;
  final DateTime createdAt;
  final DateTime? lastUsedAt;

  // Provider-specific configuration stored as key-value pairs
  // OnDevice: backend (cpu/gpu/npu), autoUnload (bool), autoUnloadTimeout (int)
  // Ollama: host (String), port (int), useHttps (bool)
  // Gateway: apiKey (String), baseUrl (String), organization (String?)
  final Map<String, dynamic> settings;

  const LLMProviderConfig({
    required this.id,
    required this.type,
    required this.name,
    required this.isActive,
    required this.createdAt,
    this.lastUsedAt,
    required this.settings,
  });

  /// Convert to JSON for persistence
  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'name': name,
    'isActive': isActive,
    'createdAt': createdAt.toIso8601String(),
    'lastUsedAt': lastUsedAt?.toIso8601String(),
    'settings': settings,
  };

  /// Create from JSON
  factory LLMProviderConfig.fromJson(Map<String, dynamic> json) {
    return LLMProviderConfig(
      id: json['id'] as String,
      type: LLMProviderType.values.byName(json['type'] as String),
      name: json['name'] as String,
      isActive: json['isActive'] as bool,
      createdAt: DateTime.parse(json['createdAt'] as String),
      lastUsedAt: json['lastUsedAt'] != null
          ? DateTime.parse(json['lastUsedAt'] as String)
          : null,
      settings: json['settings'] as Map<String, dynamic>,
    );
  }

  /// Create a copy with modified fields
  LLMProviderConfig copyWith({
    String? id,
    LLMProviderType? type,
    String? name,
    bool? isActive,
    DateTime? createdAt,
    DateTime? lastUsedAt,
    Map<String, dynamic>? settings,
  }) {
    return LLMProviderConfig(
      id: id ?? this.id,
      type: type ?? this.type,
      name: name ?? this.name,
      isActive: isActive ?? this.isActive,
      createdAt: createdAt ?? this.createdAt,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      settings: settings ?? this.settings,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;

    return other is LLMProviderConfig && other.id == id;
  }

  @override
  int get hashCode => id.hashCode;
}
