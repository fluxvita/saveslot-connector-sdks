import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:saveslot_connector/saveslot_connector.dart';

import 'demo_provider.dart';
import 'demo_record.dart';

void main() => runApp(const DemoApp());

/// How the connector describes itself to the user.
const manifest = ConnectorManifest(
  id: 'com.example.connectordemo',
  name: 'Saveslot Demo',
  description: 'Records each tap on the Sync button.',
  logo: 'https://example.com/logo.png',
  version: '1.0.0',
  publisher: 'Example',
  platforms: [ConnectorPlatform.flutter],
  packages: {ConnectorPlatform.flutter: 'com.example.connectordemo'},
);

class DemoApp extends StatelessWidget {
  const DemoApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Saveslot Demo',
    theme: ThemeData(colorSchemeSeed: Colors.teal, useMaterial3: true),
    home: const SyncScreen(),
  );
}

/// One sync run: its records and its key are kept until it succeeds, so a retry is applied once.
class Run {
  final String key;
  final List<DemoRecord> records;

  const Run(this.key, this.records);
}

class SyncScreen extends StatefulWidget {
  const SyncScreen({super.key});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  // The service's address and a connection credential, entered by hand for now.
  final _baseUrl = TextEditingController();
  final _credential = TextEditingController();
  String _status = "Enter the service's address and a credential, then sync.";
  bool _syncing = false;
  Run? _pending;

  @override
  void initState() {
    super.initState();
    _baseUrl.addListener(() => setState(() {}));
    _credential.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _baseUrl.dispose();
    _credential.dispose();
    super.dispose();
  }

  Future<void> _sync() async {
    final run = _pending ??= _newRun();
    setState(() {
      _syncing = true;
      _status = 'Syncing…';
    });
    String status;
    try {
      final sdk = _connect(_baseUrl.text.trim(), _credential.text.trim());
      await sdk.init();
      final result = await sdk.write(run.records, key: run.key);
      _pending = null;
      status =
          'Written: ${result.created} created, ${result.replayed} already written, '
          '${result.pending} waiting for you.';
    } on SaveslotException catch (e) {
      status = 'Failed (${e.code}): ${e.message}${e.cause == null ? '' : '\n${e.cause}'}';
    }
    if (mounted) {
      setState(() {
        _status = status;
        _syncing = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ready =
        !_syncing && _baseUrl.text.trim().isNotEmpty && _credential.text.trim().isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: Text(manifest.name)),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextField(
              controller: _baseUrl,
              decoration: const InputDecoration(
                labelText: 'Service URL',
                border: OutlineInputBorder(),
              ),
              keyboardType: TextInputType.url,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _credential,
              decoration: const InputDecoration(
                labelText: 'Credential',
                border: OutlineInputBorder(),
              ),
              obscureText: true,
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(onPressed: ready ? _sync : null, child: const Text('Sync')),
            ),
            const SizedBox(height: 12),
            Text(_status),
          ],
        ),
      ),
    );
  }
}

/// The SDK, built with these settings: built again when they change.
ConnectorClient _connect(String baseUrl, String credential) {
  ConnectorClient.reset();
  return ConnectorClient.builder()
      .setManifest(manifest)
      .setBaseUrl(baseUrl)
      .setCredential(credential)
      // The slot's IANA time zone; the flutter_timezone package gives the device's own.
      .setProvider(const DemoProvider('UTC'))
      .build();
}

/// What the connector collected: here, one tap.
Run _newRun() => Run(_uuid(), [DemoRecord(_uuid(), DateTime.now(), defaultTargetPlatform.name)]);

final _random = Random.secure();

String _uuid() {
  final b = List<int>.generate(16, (_) => _random.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}
