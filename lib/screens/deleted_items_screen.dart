import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/app_state.dart';
import '../data/models.dart';
import '../widgets/common.dart';
import 'accounts_screen.dart';

/// Deleted accounts and categories. Their past transactions are kept; each
/// can be restored.
class DeletedItemsScreen extends StatelessWidget {
  const DeletedItemsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final accounts = s.accounts.where((a) => a.deleted).toList();
    // Subcategories go with their parent, so list top-level ones and any
    // subcategory deleted on its own.
    final categories = s.categories
        .where((c) => c.deleted && (c.parentId == null || !s.isDeletedCategory(c.parentId)))
        .toList();

    Widget restore(Future<void> Function() action) => TextButton(
          onPressed: () async {
            await action();
            await s.changed();
          },
          child: const Text('Restore'),
        );

    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(text, style: Theme.of(context).textTheme.titleSmall),
        );

    return Scaffold(
      appBar: AppBar(title: const Text('Deleted items')),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Text(
              'Deleted accounts and categories stay on their past transactions, marked with a bin icon. '
              'They are left out of lists, totals, budgets and pickers.',
            ),
          ),
          header('Accounts'),
          if (accounts.isEmpty) const EmptyHint('No deleted accounts.'),
          for (final a in accounts)
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(a.name),
              subtitle: Text(a.group),
              trailing: restore(() => s.db.restoreAccount(a.id!)),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AccountDetailScreen(account: a))),
            ),
          header('Categories'),
          if (categories.isEmpty) const EmptyHint('No deleted categories.'),
          for (final c in categories)
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(s.categoryLabel(c.id)),
              subtitle: Text(c.type == TxnType.income ? 'Income' : 'Expense'),
              trailing: restore(() => s.db.restoreCategory(c.id!)),
            ),
        ],
      ),
    );
  }
}
