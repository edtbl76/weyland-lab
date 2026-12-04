// The state idiom (provider + ChangeNotifier): a request's loading, ready and failed states, for the list and for one
// item. Screens watch a store; the store owns the calls. B270.
import 'package:flutter/foundation.dart';

import 'api.dart';

/// One request's state.
sealed class Loadable<T> {
  const Loadable();
}

class Loading<T> extends Loadable<T> {
  const Loading();
}

class Ready<T> extends Loadable<T> {
  const Ready(this.data);
  final T data;
}

class Failed<T> extends Loadable<T> {
  const Failed(this.error);
  final ApiError error;
}

/// Runs [call] into a store's state, notifying on each change.
abstract class _RequestStore<T> extends ChangeNotifier {
  Loadable<T> state = const Loading();

  Future<void> run(Future<T> Function() call) async {
    state = Loading<T>();
    notifyListeners();
    try {
      state = Ready(await call());
    } on ApiError catch (e) {
      state = Failed(e);
    }
    notifyListeners();
  }
}

/// The list of items.
class ItemsStore extends _RequestStore<ItemPage> {
  ItemsStore(this.api);
  final ItemsApi api;

  Future<void> load() => run(api.list);
}

/// One item, by the id its route carries.
class ItemStore extends _RequestStore<Item> {
  ItemStore(this.api, this.id);
  final ItemsApi api;
  final String id;

  Future<void> load() => run(() => api.get(id));
}
