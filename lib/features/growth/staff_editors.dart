part of 'staff_panel.dart';

class _GrowthField {
  const _GrowthField(
    this.key,
    this.label,
    this.initial, {
    this.choices,
    this.validate,
    this.inputType,
    this.helper,
    this.optional = false,
    this.readOnly = false,
    this.multiline = false,
  });

  final String key, label;
  final Object? initial;
  final Map<String, String>? choices;
  final String? Function(String)? validate;
  final TextInputType? inputType;
  final String? helper;
  final bool optional, readOnly, multiline;
}

_GrowthField _whole(
  String key,
  String label,
  Object? initial, {
  bool optional = false,
}) => _GrowthField(
  key,
  label,
  initial,
  optional: optional,
  inputType: TextInputType.number,
  validate: (value) {
    final parsed = int.tryParse(value);
    return parsed != null && parsed > 0 && parsed <= 2147483647
        ? null
        : 'Enter a positive whole number.';
  },
);

_GrowthField _currency(
  String key,
  String label,
  Object? initial, {
  bool optional = false,
  bool positive = false,
}) => _GrowthField(
  key,
  label,
  initial is num ? _rupeeText(initial.toInt()) : '',
  optional: optional,
  inputType: const TextInputType.numberWithOptions(decimal: true),
  validate: (value) {
    final parsed = _parseRupees(value);
    return parsed != null && (!positive || parsed > 0)
        ? null
        : 'Enter a valid rupee amount.';
  },
);

_GrowthField _dateTime(
  String key,
  String label,
  Object? initial, {
  bool optional = false,
}) => _GrowthField(
  key,
  label,
  initial is String ? _displayIndia(initial) : '',
  optional: optional,
  inputType: TextInputType.datetime,
  helper: 'YYYY-MM-DD HH:MM',
  validate: (value) =>
      _parseIndia(value) == null ? 'Use YYYY-MM-DD HH:MM.' : null,
);

String _rupeeText(int paise) =>
    '${paise ~/ 100}.${(paise % 100).toString().padLeft(2, '0')}';

int? _parseRupees(String value) {
  if (!RegExp(r'^\d{1,7}(\.\d{1,2})?$').hasMatch(value)) return null;
  final parts = value.split('.');
  final whole = int.parse(parts.first);
  final paise = parts.length == 1 ? 0 : int.parse(parts[1].padRight(2, '0'));
  return whole * 100 + paise;
}

String _displayIndia(String value) {
  final instant = DateTime.tryParse(value);
  if (instant == null) return '';
  final india = growthIndiaTime(instant);
  final hour = india.hour.toString().padLeft(2, '0');
  final minute = india.minute.toString().padLeft(2, '0');
  return '${growthDate(india)} $hour:$minute';
}

DateTime? _parseIndia(String value) {
  if (!RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$').hasMatch(value)) return null;
  final instant = DateTime.tryParse('${value.replaceFirst(' ', 'T')}:00+05:30');
  if (instant == null || _displayIndia(instant.toIso8601String()) != value) {
    return null;
  }
  return instant;
}

class _GrowthEditor extends StatefulWidget {
  const _GrowthEditor({
    required this.title,
    required this.fields,
    required this.save,
    required this.tr,
    required this.description,
  });

  final String title, description;
  final List<_GrowthField> fields;
  final Future<void> Function(Map<String, Object?>) save;
  final String Function(String) tr;

  @override
  State<_GrowthEditor> createState() => _GrowthEditorState();
}

class _GrowthEditorState extends State<_GrowthEditor> {
  final _form = GlobalKey<FormState>();
  final _controls = <String, TextEditingController>{};
  final _values = <String, Object?>{};
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    for (final field in widget.fields) {
      final choices = field.choices;
      if (field.initial is bool) {
        _values[field.key] = field.initial;
      } else if (choices != null) {
        _values[field.key] = choices.containsKey(field.initial)
            ? field.initial
            : null;
      } else {
        _controls[field.key] = TextEditingController(
          text: field.initial?.toString() ?? '',
        );
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _controls.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving || _form.currentState?.validate() != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save({
        ..._values,
        for (final entry in _controls.entries)
          entry.key: entry.value.text.trim(),
      });
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _error = growthError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _input(_GrowthField field) {
    final tr = widget.tr;
    final choices = field.choices;
    final decoration = InputDecoration(
      labelText: tr(field.label),
      helperText: field.helper,
    );
    if (field.initial is bool) {
      return SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(tr(field.label)),
        value: _values[field.key] == true,
        onChanged: _saving
            ? null
            : (value) => setState(() => _values[field.key] = value),
      );
    }
    if (choices != null) {
      return DropdownButtonFormField<String>(
        initialValue: _values[field.key] as String?,
        decoration: decoration,
        isExpanded: true,
        items: [
          for (final choice in choices.entries)
            DropdownMenuItem(
              value: choice.key,
              child: Text(choice.value, overflow: TextOverflow.ellipsis),
            ),
        ],
        validator: (value) =>
            value == null && !field.optional ? tr('Required') : null,
        onChanged: _saving ? null : (value) => _values[field.key] = value,
      );
    }
    return TextFormField(
      controller: _controls[field.key],
      readOnly: field.readOnly,
      enabled: !_saving,
      minLines: field.multiline ? 3 : 1,
      maxLines: field.multiline ? 6 : 1,
      keyboardType: field.inputType,
      decoration: decoration,
      validator: (value) {
        final text = value?.trim() ?? '';
        if (text.isEmpty) return field.optional ? null : tr('Required');
        final error = field.validate?.call(text);
        return error == null ? null : tr(error);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    return AlertDialog(
      title: Text(tr(widget.title)),
      content: SizedBox(
        width: 470,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (widget.description.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: SelectableText(widget.description),
                  ),
                for (final field in widget.fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _input(field),
                  ),
                if (_error case final error?)
                  Text(
                    error,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(tr('Back')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}

class _ComboEditor extends StatefulWidget {
  const _ComboEditor({
    required this.tr,
    required this.productOptions,
    required this.row,
    required this.save,
  });

  final String Function(String) tr;
  final Map<String, String> productOptions;
  final Map<String, dynamic> row;
  final Future<void> Function(String, Map<String, int>, bool) save;

  @override
  State<_ComboEditor> createState() => _ComboEditorState();
}

class _ComboEditorState extends State<_ComboEditor> {
  late String? _product;
  late Map<String, int> _parts;
  late bool _active;
  String? _newPart, _error;
  bool _saving = false;

  int get _unitCount => _parts.values.fold(0, (total, count) => total + count);

  @override
  void initState() {
    super.initState();
    final id = growthText(widget.row, 'product_id');
    _product = id.isEmpty ? null : id;
    _active = widget.row['active'] != false;
    _parts = growthObject(
      widget.row['components'],
    ).map((key, value) => MapEntry(key, (value as num).toInt()));
  }

  Future<void> _save() async {
    final product = _product;
    if (_saving) return;
    if (product == null || _unitCount < 2 || _unitCount > 20) {
      setState(
        () => _error = widget.tr(
          'Select a product and 2 to 20 total component units.',
        ),
      );
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.save(product, _parts, _active);
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (mounted) setState(() => _error = growthError(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final options = widget.productOptions;
    final available = options.entries.where(
      (entry) => entry.key != _product && !_parts.containsKey(entry.key),
    );
    return AlertDialog(
      title: Text(tr('Combo recipe')),
      content: SizedBox(
        width: 470,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _product,
                isExpanded: true,
                decoration: InputDecoration(labelText: tr('Sell as')),
                items: [
                  for (final item in options.entries)
                    DropdownMenuItem(
                      value: item.key,
                      child: Text(item.value, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _saving || widget.row['product_id'] != null
                    ? null
                    : (value) {
                        setState(() {
                          _product = value;
                          _parts.remove(value);
                          _newPart = null;
                        });
                      },
              ),
              const SizedBox(height: 12),
              if (available.isNotEmpty && _unitCount < 20)
                Row(
                  children: [
                    Expanded(
                      child: DropdownButtonFormField<String>(
                        key: ValueKey((_product, _parts.length)),
                        initialValue: _newPart,
                        isExpanded: true,
                        decoration: InputDecoration(labelText: tr('Product')),
                        items: [
                          for (final item in available)
                            DropdownMenuItem(
                              value: item.key,
                              child: Text(
                                item.value,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: _saving
                            ? null
                            : (value) => setState(() => _newPart = value),
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Add component'),
                      onPressed: _saving || _newPart == null
                          ? null
                          : () {
                              setState(() {
                                _parts[_newPart!] = 1;
                                _newPart = null;
                              });
                            },
                      icon: const Icon(Icons.add_circle_outline),
                    ),
                  ],
                ),
              for (final part in _parts.entries)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(options[part.key] ?? tr('Product')),
                  subtitle: Text('${tr('Quantity')} ${part.value}'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: tr('Remove component'),
                        onPressed: _saving
                            ? null
                            : () {
                                setState(() {
                                  if (part.value == 1) {
                                    _parts.remove(part.key);
                                  } else {
                                    _parts[part.key] = part.value - 1;
                                  }
                                  _newPart = null;
                                });
                              },
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                      IconButton(
                        tooltip: tr('Add component'),
                        onPressed: _saving || _unitCount >= 20
                            ? null
                            : () => setState(() {
                                _parts[part.key] = part.value + 1;
                                _newPart = null;
                              }),
                        icon: const Icon(Icons.add_circle_outline),
                      ),
                    ],
                  ),
                ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr('Active')),
                value: _active,
                onChanged: _saving
                    ? null
                    : (value) => setState(() => _active = value),
              ),
              if (_error case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: Text(tr('Back')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(tr('Save')),
        ),
      ],
    );
  }
}
