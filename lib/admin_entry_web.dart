import 'package:flutter/material.dart';

import 'admin_entry.dart' deferred as admin;
import 'features/customer/localization.dart';

Widget buildAdminRoute() => const _AdminRoute();

class _AdminRoute extends StatefulWidget {
  const _AdminRoute();

  @override
  State<_AdminRoute> createState() => _AdminRouteState();
}

class _AdminRouteState extends State<_AdminRoute> {
  late Future<void> _load = admin.loadLibrary();

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _load,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => setState(() => _load = admin.loadLibrary()),
              child: Text(cx(context, 'Retry opening staff tools')),
            ),
          ),
        );
      }
      if (snapshot.connectionState == ConnectionState.done) {
        return admin.buildAdminRoute();
      }
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    },
  );
}
