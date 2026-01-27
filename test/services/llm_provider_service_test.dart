import 'package:flutter_test/flutter_test.dart';
import 'package:private_chat_hub/models/llm_provider.dart';
import 'package:private_chat_hub/services/llm_provider_service.dart';
import 'package:private_chat_hub/services/storage_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('LLMProviderService Migration Tests', () {
    late LLMProviderService providerService;
    late StorageService storageService;

    setUp(() async {
      // Set up clean shared preferences for each test
      SharedPreferences.setMockInitialValues({});
      storageService = StorageService();
      await storageService.init();
      providerService = LLMProviderService(storageService);
    });

    test('migration skipped when no legacy config exists', () async {
      // No old config keys exist
      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, false);
      expect(storageService.getBool('llm_provider_migration_v1'), true);
    });

    test('migration skipped when already migrated', () async {
      // Set migration flag
      await storageService.setBool('llm_provider_migration_v1', true);

      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, false);
    });

    test('migrate from onDevice mode with full config', () async {
      // Set up legacy config - onDevice mode
      await storageService.setString('inference_mode', 'onDevice');
      await storageService.setString('litert_preferred_backend', 'npu');
      await storageService.setBool('litert_auto_unload', false);
      await storageService.setInt('litert_auto_unload_timeout', 10);
      await storageService.setString('last_on_device_model', 'gemma3-1b');
      await storageService.setString('last_remote_model', 'llama3');

      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, true);

      // Verify OnDevice provider was created/updated correctly
      final providers = providerService.getProviders();
      final onDeviceProvider = providers.firstWhere(
        (p) => p.type == LLMProviderType.onDevice,
      );

      expect(onDeviceProvider.isActive, true);
      expect(onDeviceProvider.settings['backend'], 'npu');
      expect(onDeviceProvider.settings['autoUnload'], false);
      expect(onDeviceProvider.settings['autoUnloadTimeout'], 10);
      expect(onDeviceProvider.settings['lastModelUsed'], 'gemma3-1b');

      // Verify Ollama provider exists but inactive
      final ollamaProvider = providers.firstWhere(
        (p) => p.type == LLMProviderType.ollama,
      );
      expect(ollamaProvider.isActive, false);
      expect(ollamaProvider.settings['lastModelUsed'], 'llama3');

      // Verify active provider
      final activeProvider = providerService.getActiveProvider();
      expect(activeProvider?.type, LLMProviderType.onDevice);
    });

    test('migrate from remote mode with minimal config', () async {
      // Set up legacy config - remote (Ollama) mode
      await storageService.setString('inference_mode', 'remote');
      await storageService.setString('last_remote_model', 'mistral');

      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, true);

      // Verify Ollama provider is active
      final providers = providerService.getProviders();
      final ollamaProvider = providers.firstWhere(
        (p) => p.type == LLMProviderType.ollama,
      );

      expect(ollamaProvider.isActive, true);
      expect(ollamaProvider.settings['lastModelUsed'], 'mistral');

      // Verify OnDevice provider exists but inactive
      final onDeviceProvider = providers.firstWhere(
        (p) => p.type == LLMProviderType.onDevice,
      );
      expect(onDeviceProvider.isActive, false);

      // Verify active provider
      final activeProvider = providerService.getActiveProvider();
      expect(activeProvider?.type, LLMProviderType.ollama);
    });

    test('migrate with default values when settings missing', () async {
      // Minimal legacy config
      await storageService.setString('inference_mode', 'onDevice');

      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, true);

      // Verify defaults were applied
      final providers = providerService.getProviders();
      final onDeviceProvider = providers.firstWhere(
        (p) => p.type == LLMProviderType.onDevice,
      );

      expect(onDeviceProvider.settings['backend'], 'gpu'); // Default
      expect(onDeviceProvider.settings['autoUnload'], true); // Default
      expect(onDeviceProvider.settings['autoUnloadTimeout'], 5); // Default
      expect(onDeviceProvider.settings.containsKey('lastModelUsed'), false);
    });

    test('migration preserves existing Gateway providers', () async {
      // Add a Gateway provider before migration
      await providerService.addProvider(
        type: LLMProviderType.gateway,
        name: 'OpenAI',
        settings: {'apiKey': 'sk-test', 'baseUrl': 'https://api.openai.com'},
      );

      // Set up legacy config
      await storageService.setString('inference_mode', 'remote');

      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, true);

      // Verify all three providers exist
      final providers = providerService.getProviders();
      expect(providers.length, 3);

      final gatewayProvider = providers.firstWhere(
        (p) => p.type == LLMProviderType.gateway,
      );
      expect(gatewayProvider.name, 'OpenAI');
      expect(gatewayProvider.isActive, false); // Ollama is active
      expect(gatewayProvider.settings['apiKey'], 'sk-test');
    });

    test(
      'migration updates existing providers instead of duplicating',
      () async {
        // Create initial provider (simulating first-run defaults)
        final initialProviders = providerService.getProviders();
        expect(initialProviders.length, 1); // Default OnDevice provider

        // Set up legacy config
        await storageService.setString('inference_mode', 'onDevice');
        await storageService.setString('litert_preferred_backend', 'cpu');
        await storageService.setString('last_on_device_model', 'phi3-mini');

        final migrated = await providerService.migrateFromInferenceConfig();

        expect(migrated, true);

        // Verify no duplicates - should have OnDevice + Ollama only
        final providers = providerService.getProviders();
        expect(providers.length, 2);

        final onDeviceProviders = providers
            .where((p) => p.type == LLMProviderType.onDevice)
            .toList();
        expect(onDeviceProviders.length, 1); // No duplicate

        // Verify settings were merged
        expect(onDeviceProviders.first.settings['backend'], 'cpu');
        expect(onDeviceProviders.first.settings['lastModelUsed'], 'phi3-mini');
      },
    );

    test('migration sets correct active provider ID', () async {
      await storageService.setString('inference_mode', 'remote');

      final migrated = await providerService.migrateFromInferenceConfig();

      expect(migrated, true);

      // Verify active provider ID was persisted
      final activeId = storageService.getString('active_provider_id');
      expect(activeId, isNotNull);

      final activeProvider = providerService.getActiveProvider();
      expect(activeProvider?.id, activeId);
      expect(activeProvider?.type, LLMProviderType.ollama);
    });

    test('migration is idempotent - running twice has no effect', () async {
      await storageService.setString('inference_mode', 'onDevice');
      await storageService.setString('last_on_device_model', 'model1');

      // First migration
      final migrated1 = await providerService.migrateFromInferenceConfig();
      expect(migrated1, true);

      final providers1 = providerService.getProviders();
      final count1 = providers1.length;
      final activeId1 = storageService.getString('active_provider_id');

      // Second migration attempt
      final migrated2 = await providerService.migrateFromInferenceConfig();
      expect(migrated2, false); // Already migrated

      final providers2 = providerService.getProviders();
      final count2 = providers2.length;
      final activeId2 = storageService.getString('active_provider_id');

      // Nothing should change
      expect(count2, count1);
      expect(activeId2, activeId1);
    });
  });

  group('LLMProviderService Basic Tests', () {
    late LLMProviderService providerService;
    late StorageService storageService;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      storageService = StorageService();
      await storageService.init();
      providerService = LLMProviderService(storageService);
    });

    test('getProviders returns default OnDevice provider on first run', () {
      final providers = providerService.getProviders();

      expect(providers.length, 1);
      expect(providers.first.type, LLMProviderType.onDevice);
      expect(providers.first.name, 'On-Device');
      expect(providers.first.isActive, true);
      expect(providers.first.settings['backend'], 'gpu');
    });

    test('addProvider creates new provider correctly', () async {
      final newProvider = await providerService.addProvider(
        type: LLMProviderType.ollama,
        name: 'My Ollama',
        settings: {'host': '192.168.1.100', 'port': 11434},
      );

      expect(newProvider.type, LLMProviderType.ollama);
      expect(newProvider.name, 'My Ollama');
      expect(newProvider.settings['host'], '192.168.1.100');

      final providers = providerService.getProviders();
      expect(providers.length, 2);
    });

    test('setActiveProvider updates active flag correctly', () async {
      // Add second provider
      final ollamaProvider = await providerService.addProvider(
        type: LLMProviderType.ollama,
        name: 'Ollama',
        settings: {},
      );

      // Switch to new provider
      await providerService.setActiveProvider(ollamaProvider.id);

      final activeProvider = providerService.getActiveProvider();
      expect(activeProvider?.id, ollamaProvider.id);
      expect(activeProvider?.type, LLMProviderType.ollama);

      // Verify only one provider is active
      final providers = providerService.getProviders();
      final activeCount = providers.where((p) => p.isActive).length;
      expect(activeCount, 1);
    });
  });
}
