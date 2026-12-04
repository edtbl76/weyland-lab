// The screens (adapted v2): home, the list with its loading, empty and error states and the create form, and the
// detail screen for the id its route carries. B270.
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'api.dart';
import 'store.dart';

/// Service-name token for the golden-path scaffolder (mirrors `golden-<lang>-<framework>`).
/// `scripts/new-service.sh mobile/flutter <name>` rewrites this to the real service name.
const String serviceName = 'golden-flutter';

/// The known payload Home renders.
const String greeting = 'hello, weyland';

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text(serviceName)),
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The Key is a stable hook for scaffolded services.
            const Text(greeting, key: Key('greeting')),
            TextButton(onPressed: () => Navigator.pushNamed(context, '/items'), child: const Text('Items')),
          ],
        ),
      ),
    );
  }
}

/// The v2 error envelope, rendered: its message, its code and the request id to quote when asking about it.
class ErrorPanel extends StatelessWidget {
  const ErrorPanel(this.error, {super.key});
  final ApiError error;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;
    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(error.message, style: TextStyle(color: color)),
          Text('${error.code}${error.requestId.isEmpty ? '' : ' · request ${error.requestId}'}'),
        ],
      ),
    );
  }
}

class ItemsPage extends StatelessWidget {
  const ItemsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.watch<ItemsStore>().state;
    return Scaffold(
      appBar: AppBar(title: const Text('Items')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          switch (state) {
            Loading() => const Text('Loading items…'),
            Failed(:final error) => ErrorPanel(error),
            Ready(:final data) when data.items.isEmpty => const Text('No items yet.'),
            Ready(:final data) => Column(
              children: [
                for (final item in data.items)
                  ListTile(
                    key: Key('item-${item.id}'),
                    title: Text(item.name),
                    onTap: () => Navigator.pushNamed(context, '/items/${item.id}'),
                  ),
              ],
            ),
          },
          const CreateItemForm(),
        ],
      ),
    );
  }
}

/// The create-item form: Form validators catch what the client can know (a name is required); the backend validates
/// the rest, and a 422's field errors show beside their fields. On success it opens the new item.
class CreateItemForm extends StatefulWidget {
  const CreateItemForm({super.key});

  @override
  State<CreateItemForm> createState() => _CreateItemFormState();
}

class _CreateItemFormState extends State<CreateItemForm> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _tags = TextEditingController();
  ApiError? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    _tags.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() => _error = null);
    if (!_form.currentState!.validate()) return;
    setState(() => _saving = true);
    final api = context.read<ItemsApi>();
    try {
      final item = await api.create(_name.text, parseTags(_tags.text));
      if (!mounted) return;
      setState(() => _saving = false);
      await Navigator.pushNamed(context, '/items/${item.id}');
    } on ApiError catch (e) {
      setState(() {
        _error = e;
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Form(
      key: _form,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            key: const Key('name'),
            controller: _name,
            decoration: const InputDecoration(labelText: 'Name'),
            validator: (v) => (v ?? '').trim().isEmpty ? 'Name is required' : null,
            forceErrorText: _error?.fields['name'],
          ),
          TextFormField(
            key: const Key('tags'),
            controller: _tags,
            decoration: const InputDecoration(labelText: 'Tags (comma-separated)'),
            forceErrorText: _error?.fields['tags'],
          ),
          if (_error case final error?) ErrorPanel(error),
          FilledButton(onPressed: _saving ? null : _submit, child: Text(_saving ? 'Saving…' : 'Create item')),
        ],
      ),
    );
  }
}

class ItemDetailPage extends StatelessWidget {
  const ItemDetailPage({super.key});

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ItemStore>();
    return Scaffold(
      appBar: AppBar(title: Text('Item ${store.id}')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: switch (store.state) {
          Loading() => const Text('Loading item…'),
          Failed(:final error) => ErrorPanel(error),
          Ready(:final data) => Column(
            key: Key('item-${data.id}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(data.name, style: Theme.of(context).textTheme.headlineSmall),
              if (data.tags.isEmpty)
                const Text('No tags.')
              else
                Wrap(spacing: 8, children: [for (final t in data.tags) Chip(label: Text(t))]),
            ],
          ),
        },
      ),
    );
  }
}

class NotFoundPage extends StatelessWidget {
  const NotFoundPage(this.route, {super.key});
  final String route;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Not found')),
    body: Center(child: Text('No page at $route.')),
  );
}
