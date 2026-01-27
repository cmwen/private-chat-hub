import 'dart:async';
import 'dart:convert';
import 'package:private_chat_hub/models/llm_provider.dart';
import 'package:private_chat_hub/services/llm_service.dart';
import 'package:private_chat_hub/services/storage_service.dart';
import 'package:uuid/uuid.dart';

/// Central service for managing LLM providers
///
/// Responsibilities:
/// - Register and manage provider instances (OnDevice, Ollama, API Gateway)
/// - Track the currently active provider
/// - Provide unified interface for model management
/// - Persist provider configurations to storage
///
/// This is the single source of truth for all LLM provider state in the app.
class LLMProviderService {
  final StorageService _storage;
  final Map<String, LLMService> _serviceInstances = {};

  static const String _providersKey = 'llm_providers';
  static const String _activeProviderKey = 'active_provider_id';

  final StreamController<String> _activeProviderController =
      StreamController<String>.broadcast();

  LLMProviderService(this._storage);

  /// Stream of active provider ID changes
  ///
  /// Listen to this to react to provider switches in the UI
  Stream<String> get activeProviderStream => _activeProviderController.stream;

  /// Get all configured providers
  List<LLMProviderConfig> getProviders() {
    final jsonString = _storage.getString(_providersKey);
    if (jsonString == null) {
      // First run - create default on-device provider
      final defaults = _createDefaultProviders();
      _saveProvidersSync(defaults); // Save immediately
      return defaults;
    }

    try {
      final List<dynamic> jsonList = jsonDecode(jsonString);
      return jsonList
          .map(
            (json) => LLMProviderConfig.fromJson(json as Map<String, dynamic>),
          )
          .toList();
    } catch (e) {
      _log('Failed to load providers: $e');
      final defaults = _createDefaultProviders();
      _saveProvidersSync(defaults);
      return defaults;
    }
  }

  /// Create default providers on first run
  List<LLMProviderConfig> _createDefaultProviders() {
    return [
      LLMProviderConfig(
        id: const Uuid().v4(),
        type: LLMProviderType.onDevice,
        name: 'On-Device',
        isActive: true,
        createdAt: DateTime.now(),
        settings: {
          'backend': 'gpu',
          'autoUnload': true,
          'autoUnloadTimeout': 5,
        },
      ),
    ];
  }

  /// Save providers to storage (synchronous wrapper)
  void _saveProvidersSync(List<LLMProviderConfig> providers) {
    final jsonString = jsonEncode(providers.map((p) => p.toJson()).toList());
    _storage.setStringSync(_providersKey, jsonString);
  }

  /// Save providers to storage (async)
  Future<void> _saveProviders(List<LLMProviderConfig> providers) async {
    final jsonString = jsonEncode(providers.map((p) => p.toJson()).toList());
    await _storage.setString(_providersKey, jsonString);
  }

  /// Get active provider configuration
  LLMProviderConfig? getActiveProvider() {
    final providers = getProviders();
    final activeId = _storage.getString(_activeProviderKey);

    if (activeId != null) {
      try {
        return providers.firstWhere((p) => p.id == activeId);
      } catch (_) {
        // Active ID not found, fallback below
      }
    }

    // Fallback to first active or first provider
    try {
      return providers.firstWhere((p) => p.isActive);
    } catch (_) {
      return providers.isNotEmpty ? providers.first : null;
    }
  }

  /// Set active provider
  Future<void> setActiveProvider(String providerId) async {
    final providers = getProviders();

    // Find the provider
    LLMProviderConfig? targetProvider;
    try {
      targetProvider = providers.firstWhere((p) => p.id == providerId);
    } catch (_) {
      _log('Provider not found: $providerId');
      return;
    }

    // Update active flag and last used timestamp
    final updatedProviders = providers
        .map(
          (p) => p.copyWith(
            isActive: p.id == providerId,
            lastUsedAt: p.id == providerId ? DateTime.now() : p.lastUsedAt,
          ),
        )
        .toList();

    await _saveProviders(updatedProviders);
    await _storage.setString(_activeProviderKey, providerId);

    _activeProviderController.add(providerId);
    _log(
      'Active provider: ${targetProvider.name} (${targetProvider.type.displayName})',
    );
  }

  /// Register a service instance for a provider
  ///
  /// Call this to bind an LLMService implementation to a provider config.
  /// Example:
  /// ```dart
  /// final onDeviceService = OnDeviceLLMService(storage);
  /// providerService.registerServiceInstance(provider.id, onDeviceService);
  /// ```
  void registerServiceInstance(String providerId, LLMService service) {
    _serviceInstances[providerId] = service;
    _log('Registered service for provider: $providerId');
  }

  /// Unregister a service instance
  void unregisterServiceInstance(String providerId) {
    final service = _serviceInstances.remove(providerId);
    if (service != null) {
      service.dispose();
      _log('Unregistered service for provider: $providerId');
    }
  }

  /// Get service instance for active provider
  LLMService? getActiveService() {
    final activeProvider = getActiveProvider();
    if (activeProvider == null) return null;

    return _serviceInstances[activeProvider.id];
  }

  /// Get service instance for specific provider
  LLMService? getService(String providerId) {
    return _serviceInstances[providerId];
  }

  /// Get available models for active provider
  Future<List<ModelInfo>> getModels() async {
    final service = getActiveService();
    if (service == null) return [];

    try {
      return await service.getAvailableModels();
    } catch (e) {
      _log('Failed to get models: $e');
      return [];
    }
  }

  /// Get available models for specific provider
  Future<List<ModelInfo>> getModelsForProvider(String providerId) async {
    final service = getService(providerId);
    if (service == null) return [];

    try {
      return await service.getAvailableModels();
    } catch (e) {
      _log('Failed to get models for provider $providerId: $e');
      return [];
    }
  }

  /// Check if active provider is available
  Future<bool> isActiveProviderAvailable() async {
    final service = getActiveService();
    if (service == null) return false;

    return await service.isAvailable();
  }

  /// Add a new provider configuration
  Future<LLMProviderConfig> addProvider({
    required LLMProviderType type,
    required String name,
    required Map<String, dynamic> settings,
    bool setAsActive = false,
  }) async {
    final providers = getProviders();

    final newProvider = LLMProviderConfig(
      id: const Uuid().v4(),
      type: type,
      name: name,
      isActive: setAsActive || providers.isEmpty, // First provider is active
      createdAt: DateTime.now(),
      settings: settings,
    );

    providers.add(newProvider);

    // If setting as active, deactivate others
    if (setAsActive) {
      final updated = providers
          .map((p) => p.id == newProvider.id ? p : p.copyWith(isActive: false))
          .toList();
      await _saveProviders(updated);
      await _storage.setString(_activeProviderKey, newProvider.id);
      _activeProviderController.add(newProvider.id);
    } else {
      await _saveProviders(providers);
    }

    _log(
      'Added provider: ${newProvider.name} (${newProvider.type.displayName})',
    );
    return newProvider;
  }

  /// Update provider configuration
  Future<void> updateProvider(
    String providerId,
    Map<String, dynamic> settings,
  ) async {
    final providers = getProviders();
    final index = providers.indexWhere((p) => p.id == providerId);

    if (index != -1) {
      providers[index] = providers[index].copyWith(settings: settings);
      await _saveProviders(providers);
      _log('Updated provider settings: $providerId');
    } else {
      _log('Provider not found for update: $providerId');
    }
  }

  /// Update provider name
  Future<void> updateProviderName(String providerId, String name) async {
    final providers = getProviders();
    final index = providers.indexWhere((p) => p.id == providerId);

    if (index != -1) {
      providers[index] = providers[index].copyWith(name: name);
      await _saveProviders(providers);
      _log('Updated provider name: $providerId -> $name');
    }
  }

  /// Delete a provider
  Future<void> deleteProvider(String providerId) async {
    final providers = getProviders();
    final updated = providers.where((p) => p.id != providerId).toList();

    if (updated.length == providers.length) {
      _log('Provider not found for deletion: $providerId');
      return;
    }

    // If deleted provider was active, activate first remaining provider
    final wasActive = getActiveProvider()?.id == providerId;
    if (wasActive && updated.isNotEmpty) {
      await setActiveProvider(updated.first.id);
    }

    await _saveProviders(updated);

    // Unregister and dispose service
    unregisterServiceInstance(providerId);

    _log('Deleted provider: $providerId');
  }

  /// Get providers by type
  List<LLMProviderConfig> getProvidersByType(LLMProviderType type) {
    return getProviders().where((p) => p.type == type).toList();
  }

  /// Check if a provider type is available
  bool hasProviderType(LLMProviderType type) {
    return getProviders().any((p) => p.type == type);
  }

  /// Get count of providers
  int get providerCount => getProviders().length;

  /// Dispose of all services and resources
  void dispose() {
    _activeProviderController.close();
    for (final service in _serviceInstances.values) {
      service.dispose();
    }
    _serviceInstances.clear();
  }

  /// Migrate from legacy InferenceConfigService to new provider system
  ///
  /// This method reads the old SharedPreferences keys used by InferenceConfigService
  /// and migrates them to the new LLMProviderConfig system.
  ///
  /// Migration mapping:
  /// - inferenceMode (remote/onDevice) -> Active provider type
  /// - preferredBackend -> OnDevice provider settings
  /// - autoUnload/autoUnloadTimeout -> OnDevice provider settings
  /// - lastRemoteModel -> Ollama provider lastModelUsed
  /// - lastOnDeviceModel -> OnDevice provider lastModelUsed
  ///
  /// Returns true if migration was performed, false if already migrated or no data.
  Future<bool> migrateFromInferenceConfig() async {
    const migrationKey = 'llm_provider_migration_v1';

    // Check if already migrated
    final alreadyMigrated = _storage.getBool(migrationKey) ?? false;
    if (alreadyMigrated) {
      _log('Migration already completed, skipping');
      return false;
    }

    // Check if old config exists
    final oldMode = _storage.getString('inference_mode');
    if (oldMode == null) {
      _log('No legacy config found, marking migration complete');
      await _storage.setBool(migrationKey, true);
      return false;
    }

    _log('Starting migration from InferenceConfigService...');

    // Read all old settings
    final preferredBackend =
        _storage.getString('litert_preferred_backend') ?? 'gpu';
    final autoUnload = _storage.getBool('litert_auto_unload') ?? true;
    final autoUnloadTimeout =
        _storage.getInt('litert_auto_unload_timeout') ?? 5;
    final lastRemoteModel = _storage.getString('last_remote_model');
    final lastOnDeviceModel = _storage.getString('last_on_device_model');

    // Get existing providers (might be defaults from first run)
    final existingProviders = getProviders();
    final providers = <LLMProviderConfig>[];

    // Find or create OnDevice provider
    LLMProviderConfig? onDeviceProvider =
        existingProviders
            .where((p) => p.type == LLMProviderType.onDevice)
            .isNotEmpty
        ? existingProviders.firstWhere(
            (p) => p.type == LLMProviderType.onDevice,
          )
        : null;

    if (onDeviceProvider == null) {
      // Create new OnDevice provider with migrated settings
      onDeviceProvider = LLMProviderConfig(
        id: const Uuid().v4(),
        type: LLMProviderType.onDevice,
        name: 'On-Device',
        isActive: oldMode == 'onDevice',
        createdAt: DateTime.now(),
        settings: {
          'backend': preferredBackend,
          'autoUnload': autoUnload,
          'autoUnloadTimeout': autoUnloadTimeout,
          if (lastOnDeviceModel != null) 'lastModelUsed': lastOnDeviceModel,
        },
      );
      _log('Created OnDevice provider with migrated settings');
    } else {
      // Update existing OnDevice provider with migrated settings
      final updatedSettings = Map<String, dynamic>.from(
        onDeviceProvider.settings,
      );
      updatedSettings['backend'] = preferredBackend;
      updatedSettings['autoUnload'] = autoUnload;
      updatedSettings['autoUnloadTimeout'] = autoUnloadTimeout;
      if (lastOnDeviceModel != null) {
        updatedSettings['lastModelUsed'] = lastOnDeviceModel;
      }

      onDeviceProvider = onDeviceProvider.copyWith(
        settings: updatedSettings,
        isActive: oldMode == 'onDevice',
      );
      _log('Updated existing OnDevice provider with migrated settings');
    }

    providers.add(onDeviceProvider);

    // Find or create Ollama provider
    LLMProviderConfig? ollamaProvider =
        existingProviders
            .where((p) => p.type == LLMProviderType.ollama)
            .isNotEmpty
        ? existingProviders.firstWhere((p) => p.type == LLMProviderType.ollama)
        : null;

    if (ollamaProvider == null) {
      // Create new Ollama provider
      ollamaProvider = LLMProviderConfig(
        id: const Uuid().v4(),
        type: LLMProviderType.ollama,
        name: 'Ollama',
        isActive: oldMode == 'remote',
        createdAt: DateTime.now(),
        settings: {
          if (lastRemoteModel != null) 'lastModelUsed': lastRemoteModel,
        },
      );
      _log('Created Ollama provider with migrated settings');
    } else {
      // Update existing Ollama provider
      final updatedSettings = Map<String, dynamic>.from(
        ollamaProvider.settings,
      );
      if (lastRemoteModel != null) {
        updatedSettings['lastModelUsed'] = lastRemoteModel;
      }

      ollamaProvider = ollamaProvider.copyWith(
        settings: updatedSettings,
        isActive: oldMode == 'remote',
      );
      _log('Updated existing Ollama provider with migrated settings');
    }

    providers.add(ollamaProvider);

    // Add any other existing providers (e.g., Gateway)
    for (final existing in existingProviders) {
      if (existing.type != LLMProviderType.onDevice &&
          existing.type != LLMProviderType.ollama) {
        providers.add(existing.copyWith(isActive: false));
      }
    }

    // Save migrated providers
    await _saveProviders(providers);

    // Set active provider based on old mode
    final activeProvider = oldMode == 'onDevice'
        ? onDeviceProvider
        : ollamaProvider;
    await _storage.setString(_activeProviderKey, activeProvider.id);

    // Mark migration complete
    await _storage.setBool(migrationKey, true);

    _log(
      'Migration complete: ${providers.length} providers, '
      'active: ${activeProvider.name} (${activeProvider.type.displayName})',
    );

    return true;
  }

  void _log(String message) {
    // ignore: avoid_print
    print('[LLMProviderService] $message');
  }
}

/// Extension for StorageService to add sync methods
extension StorageServiceSync on StorageService {
  /// Synchronous version of setString for initialization
  void setStringSync(String key, String value) {
    // This uses the existing synchronous storage backend
    // StorageService internally uses SharedPreferences which has setString()
    setString(key, value); // Call async version, but we're in init path
  }
}
