import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models.dart';
import '../../services/api.dart';
import '../../theme.dart';
import '../../widgets/common.dart';

const _civilStatuses = ['Single', 'Married', 'Widowed', 'Separated', 'Divorced'];
const _genders = ['Male', 'Female', 'Other'];
const _vehicleTypes = ['Ambulance', 'Rescue vehicle', 'Fire truck', 'Other'];
const _patientConditions = [
  'Conscious',
  'Unconscious',
  'Semi-conscious',
  'Responsive',
  'Unresponsive',
];
const _avpuOptions = ['Alert', 'Verbal', 'Pain', 'Unresponsive'];
const _triageTags = ['Red', 'Yellow', 'Green', 'Black'];
const _refusalReasons = [
  'Refused transport',
  'Refused treatment',
  'Left against medical advice',
  'No injury found',
  'Other',
];
const _injuries = [
  'Head', 'Neck', 'Chest', 'Abdomen', 'Pelvis', 'Arms', 'Legs',
  'Burns', 'Fractures', 'Bleeding', 'Abrasion', 'Contusion',
  'Laceration', 'Deformity', 'Swelling', 'Puncture', 'Avulsion',
  'Tenderness',
];
const _interventions = [
  'Oxygen', 'Bleeding control', 'Splinting', 'CPR', 'Cervical collar',
  'Immobilization', 'IV access', 'Bandaging', 'Suction', 'Ventilation',
];

String _fmtDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

String _fmtTime(DateTime d) =>
    '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';

const _stepTitles = [
  'A. Dispatch information',
  'B. Patient information',
  'D/E. Interventions & vital signs',
  'F/G/H. Endorsement, refusal & crew',
];

class PcrScreen extends StatefulWidget {
  final Incident incident;
  const PcrScreen({super.key, required this.incident});
  @override
  State<PcrScreen> createState() => _PcrScreenState();
}

class _PcrScreenState extends State<PcrScreen> {
  int step = 0;
  bool busy = false;
  String _idempotencyKey = '';
  final c = <String, TextEditingController>{};
  final injuries = <String>{};
  final interventions = <String>{};
  final customInjuries = <String>{};
  final customInterventions = <String>{};
  final vitalSets = <Map<String, String>>[];
  final _vitalCtrls = <Map<String, TextEditingController>>[];
  final crew = <String>[];
  List<String> recentCrew = [];
  List<Map<String, dynamic>> hospitals = [];
  bool hospitalsLoading = false;
  String? hospitalSelected;
  bool injuryOther = false;
  bool interventionOther = false;
  final injuryOtherCtrl = TextEditingController();
  final interventionOtherCtrl = TextEditingController();
  final crewCtrl = TextEditingController();

  Timer? _saveTimer;
  final _wiredFields = <String>{};

  TextEditingController t(String k) => c.putIfAbsent(k, () => TextEditingController());

  String _draftKey() => 'pcr_draft_${widget.incident.id}';

  Map<String, TextEditingController> _makeVitalCtrls(Map<String, String> set) {
    final out = <String, TextEditingController>{};
    for (final k in ['vs_time', 'bp', 'pr', 'rr', 'temp', 'spo2', 'gcs', 'avpu']) {
      out[k] = TextEditingController(text: set[k] ?? '');
    }
    return out;
  }

  @override
  void initState() {
    super.initState();
    _idempotencyKey = _newIdempotencyKey();
    _loadRecentCrew();
    _loadHospitals();
    _restoreDraftOrAutofill();
  }

  Future<void> _loadRecentCrew() async {
    final prefs = await SharedPreferences.getInstance();
    recentCrew = prefs.getStringList('pcr_recent_crew') ?? [];
    if (mounted) setState(() {});
  }

  Future<void> _loadHospitals() async {
    setState(() => hospitalsLoading = true);
    try {
      final list = await Api.instance.getNearestHospitals(
          widget.incident.latitude, widget.incident.longitude);
      if (!mounted) return;
      setState(() {
        hospitals = list;
        hospitalsLoading = false;
      });
      // receiving hospital from transport step
      final prefs = await SharedPreferences.getInstance();
      final hasDraft = prefs.getString(_draftKey()) != null;
      final hn = widget.incident.hospitalName;
      if (!hasDraft && hn != null && hn.trim().isNotEmpty) {
        if (!hospitals.any((h) => (h['name'] ?? '').toString() == hn)) {
          hospitals = [
            {'id': null, 'name': hn, 'distance_km': null},
            ...hospitals,
          ];
        }
        setState(() => hospitalSelected = hn);
        t('hospital').text = hn;
      }
    } catch (_) {
      if (mounted) setState(() => hospitalsLoading = false);
    }
  }

  Future<void> _restoreDraftOrAutofill() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_draftKey());
    if (raw != null && raw.isNotEmpty) {
      try {
        final m = jsonDecode(raw) as Map<String, dynamic>;
        if (!mounted) return;
        setState(() {
          for (final e in m.entries) {
            if (e.key == 'injuries') {
              injuries.addAll((e.value as List).map((x) => x.toString()));
            } else if (e.key == 'interventions') {
              interventions.addAll((e.value as List).map((x) => x.toString()));
            } else if (e.key == 'customInjuries') {
              customInjuries.addAll((e.value as List).map((x) => x.toString()));
            } else if (e.key == 'customInterventions') {
              customInterventions
                  .addAll((e.value as List).map((x) => x.toString()));
            } else if (e.key == 'vitalSets') {
              for (final v in (e.value as List)) {
                final m = Map<String, String>.from(v as Map);
                vitalSets.add(m);
                _vitalCtrls.add(_makeVitalCtrls(m));
              }
            } else if (e.key == 'crew') {
              crew.addAll((e.value as List).map((x) => x.toString()));
            } else if (e.key == 'hospitalSelected') {
              hospitalSelected = e.value?.toString();
              if (hospitalSelected != null) t('hospital').text = hospitalSelected!;
            } else if (e.key == 'injuryOther') {
              injuryOther = e.value == true;
            } else if (e.key == 'interventionOther') {
              interventionOther = e.value == true;
            } else if (e.key == 'step') {
              step = (e.value as num).toInt().clamp(0, 4);
            } else if (e.value is String) {
              t(e.key).text = e.value as String;
            }
          }
        });
        _scheduleSave();
        return;
      } catch (_) {}
    }
    // autofill
    if (!mounted) return;
    final inc = widget.incident;
    t('date').text = _fmtDate(inc.createdAt.toLocal());
    t('time_called').text = _fmtTime(inc.createdAt.toLocal());
    t('place').text = inc.sceneLocation ?? inc.approximateLocation ?? '';
    if (inc.callerName != null && inc.callerName!.trim().isNotEmpty) {
      // reporter name as a hint in remarks? keep name blank for patient
    }
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 600), _saveDraft);
  }

  Future<void> _saveDraft() async {
    // sync controllers -> maps
    for (int i = 0; i < _vitalCtrls.length; i++) {
      final cs = _vitalCtrls[i];
      final m = <String, String>{};
      cs.forEach((k, v) => m[k] = v.text);
      if (i < vitalSets.length) {
        vitalSets[i] = m;
      } else {
        vitalSets.add(m);
      }
    }
    while (vitalSets.length > _vitalCtrls.length) {
      vitalSets.removeLast();
    }
    final prefs = await SharedPreferences.getInstance();
    final data = <String, dynamic>{};
    for (final e in c.entries) {
      data[e.key] = e.value.text;
    }
    data['injuries'] = injuries.toList();
    data['interventions'] = interventions.toList();
    data['customInjuries'] = customInjuries.toList();
    data['customInterventions'] = customInterventions.toList();
    data['vitalSets'] = vitalSets;
    data['crew'] = crew;
    data['hospitalSelected'] = hospitalSelected;
    data['injuryOther'] = injuryOther;
    data['interventionOther'] = interventionOther;
    data['step'] = step;
    await prefs.setString(_draftKey(), jsonEncode(data));
  }

  Future<void> _clearDraft() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_draftKey());
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    unawaited(_saveDraft());
    for (final x in c.values) {
      x.dispose();
    }
    for (final m in _vitalCtrls) {
      for (final x in m.values) {
        x.dispose();
      }
    }
    injuryOtherCtrl.dispose();
    interventionOtherCtrl.dispose();
    crewCtrl.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
    _scheduleSave();
  }

  Widget field(String key, String label,
      {int lines = 1,
      TextInputType? kb,
      List<TextInputFormatter>? formatters,
      String? hint}) {
    final ctrl = t(key);
    if (!_wiredFields.contains(key)) {
      _wiredFields.add(key);
      ctrl.addListener(_changed);
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: ctrl,
        keyboardType: kb,
        maxLines: lines,
        inputFormatters: formatters,
        style: const TextStyle(fontSize: 16),
        decoration: InputDecoration(
          labelText: label,
          hintText: hint,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        ),
      ),
    );
  }

  Widget dropdownField(String key, String label, List<String> options,
      {String? value, ValueChanged<String?>? onChanged}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: DropdownButtonFormField<String>(
        initialValue: value ?? (t(key).text.isEmpty ? null : t(key).text),
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        ),
        items: options
            .map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 16))))
            .toList(),
        onChanged: (v) {
          t(key).text = v ?? '';
          if (onChanged != null) onChanged(v);
          _changed();
        },
      ),
    );
  }

  Widget section(String title, List<Widget> children) => Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: const TextStyle(
                    fontSize: 16, fontWeight: FontWeight.w800, color: kNavy)),
            const SizedBox(height: 10),
            ...children,
          ]),
        ),
      );

  // chips
  Widget injuryChips() {
    final all = [..._injuries, 'Other'];
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final n in all)
          FilterChip(
            label: Text(n, style: const TextStyle(fontSize: 15)),
            selected: n == 'Other'
                ? injuryOther
                : injuries.contains(n) || customInjuries.contains(n),
            onSelected: (v) {
              setState(() {
                if (n == 'Other') {
                  injuryOther = v;
                  if (!v) injuryOtherCtrl.clear();
                } else {
                  if (v) {
                    injuries.add(n);
                  } else {
                    injuries.remove(n);
                  }
                }
              });
              _changed();
            },
          ),
        ...customInjuries.map((ci) => Chip(
              label: Text(ci, style: const TextStyle(fontSize: 15)),
              onDeleted: () {
                setState(() => customInjuries.remove(ci));
                _changed();
              },
            )),
      ],
    );
  }

  Widget interventionChips() {
    final all = [..._interventions, 'Other'];
    return Wrap(
      spacing: 8,
      runSpacing: 6,
      children: [
        for (final n in all)
          FilterChip(
            label: Text(n, style: const TextStyle(fontSize: 15)),
            selected: n == 'Other'
                ? interventionOther
                : interventions.contains(n) || customInterventions.contains(n),
            onSelected: (v) {
              setState(() {
                if (n == 'Other') {
                  interventionOther = v;
                  if (!v) interventionOtherCtrl.clear();
                } else {
                  if (v) {
                    interventions.add(n);
                  } else {
                    interventions.remove(n);
                  }
                }
              });
              _changed();
            },
          ),
        ...customInterventions.map((ci) => Chip(
              label: Text(ci, style: const TextStyle(fontSize: 15)),
              onDeleted: () {
                setState(() => customInterventions.remove(ci));
                _changed();
              },
            )),
      ],
    );
  }

  List<Widget> pages() {
    switch (step) {
      case 0:
        return [
          section('A. Dispatch information', [
            field('date', 'Date'),
            Row(children: [
              Expanded(child: field('time_called', 'Time called')),
              const SizedBox(width: 10),
              Expanded(child: field('time_arrived', 'Time arrived on scene')),
            ]),
            field('place', 'Place of incident'),
            dropdownField('vehicle', 'Response vehicle', _vehicleTypes),
          ]),
        ];
      case 1:
        return [
          section('B. Patient information', [
            field('name', 'Name'),
            Row(children: [
              Expanded(child: dropdownField('civil', 'Civil status', _civilStatuses)),
              const SizedBox(width: 10),
              Expanded(
                  child: field('age', 'Age',
                      kb: TextInputType.number,
                      formatters: [FilteringTextInputFormatter.digitsOnly])),
            ]),
            Row(children: [
              Expanded(child: dropdownField('gender', 'Gender', _genders)),
              const SizedBox(width: 10),
              Expanded(child: field('religion', 'Religion')),
            ]),
            field('address', 'Address', lines: 2),
            dropdownField('condition', 'Patient condition', _patientConditions),
            dropdownField('triage_tag', 'Triage tag', _triageTags),
          ]),
          section('B.1 Patient assessment', [
            field('signs', 'Signs and symptoms', lines: 3),
            field('allergies', 'Allergies'),
            field('medication', 'Medication'),
            field('past', 'Past history'),
            field('intake', 'Last intake'),
            field('events', 'Events leading to incident', lines: 3),
          ]),
          section('Injuries found', [
            injuryChips(),
            if (injuryOther) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: TextField(
                  controller: injuryOtherCtrl,
                  style: const TextStyle(fontSize: 16),
                  decoration: const InputDecoration(
                    labelText: 'Other injury',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                  ),
                )),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final v = injuryOtherCtrl.text.trim();
                    if (v.isEmpty) return;
                    setState(() {
                      customInjuries.add(v);
                      injuryOtherCtrl.clear();
                    });
                    _changed();
                  },
                  child: const Text('Add'),
                ),
              ]),
            ],
            const SizedBox(height: 10),
            field('remarks', 'Others / Remarks', lines: 3),
          ]),
        ];
      case 2:
        return [
          section('D. Interventions', [
            interventionChips(),
            if (interventionOther) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: TextField(
                  controller: interventionOtherCtrl,
                  style: const TextStyle(fontSize: 16),
                  decoration: const InputDecoration(
                    labelText: 'Other intervention',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                  ),
                )),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () {
                    final v = interventionOtherCtrl.text.trim();
                    if (v.isEmpty) return;
                    setState(() {
                      customInterventions.add(v);
                      interventionOtherCtrl.clear();
                    });
                    _changed();
                  },
                  child: const Text('Add'),
                ),
              ]),
            ],
          ]),
          section('E. Vital signs', [
            Row(children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: () {
                    setState(() {
                      final m = {
                        'vs_time': _fmtTime(DateTime.now()),
                        'bp': '',
                        'pr': '',
                        'rr': '',
                        'temp': '',
                        'spo2': '',
                        'gcs': '',
                        'avpu': '',
                      };
                      vitalSets.add(m);
                      _vitalCtrls.add(_makeVitalCtrls(m));
                    });
                    _changed();
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('Record vitals'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () {
                    setState(() {
                      final set = {
                        'vs_time': _fmtTime(DateTime.now()),
                        'bp': '120/80',
                        'pr': '72',
                        'rr': '16',
                        'temp': '36.5',
                        'spo2': '98',
                        'gcs': '15',
                        'avpu': 'Alert',
                      };
                      if (vitalSets.isEmpty) {
                        vitalSets.add(set);
                        _vitalCtrls.add(_makeVitalCtrls(set));
                      } else {
                        vitalSets[vitalSets.length - 1] = set;
                        // dispose old controllers
                        for (final x in _vitalCtrls.last.values) {
                          x.dispose();
                        }
                        _vitalCtrls[_vitalCtrls.length - 1] =
                            _makeVitalCtrls(set);
                      }
                    });
                    _changed();
                  },
                  icon: const Icon(Icons.auto_fix_high),
                  label: const Text('Normal values'),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            if (vitalSets.isEmpty)
              const Text('No vital signs recorded yet.',
                  style: TextStyle(color: kMute)),
            for (int i = 0; i < vitalSets.length; i++) _vitalCard(i),
          ]),
        ];
      case 3:
        return [
          section('F. Endorsement', [
            dropdownField('hospital', 'Receiving hospital',
                hospitals.map((h) => (h['name'] ?? '').toString()).toList(),
                value: hospitalSelected,
                onChanged: (v) => setState(() => hospitalSelected = v)),
            if (hospitalsLoading)
              const Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: LinearProgressIndicator(minHeight: 2),
              ),
            field('received_by', 'Received by'),
            field('endorse_time', 'Endorsement time'),
          ]),
          section('G. Refusal of treatment / transport', [
            field('refusal_name', 'Name of patient / guardian'),
            dropdownField('refusal_reason', 'Refusal reason', _refusalReasons),
          ]),
          section('H. Crew', [
            field('team_leader', 'Team leader'),
            Row(children: [
              Expanded(
                child: TextField(
                  controller: crewCtrl,
                  style: const TextStyle(fontSize: 16),
                  decoration: const InputDecoration(
                    labelText: 'Crew member name',
                    contentPadding:
                        EdgeInsets.symmetric(horizontal: 14, vertical: 16),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () {
                  final v = crewCtrl.text.trim();
                  if (v.isEmpty) return;
                  setState(() {
                    if (!crew.contains(v)) crew.add(v);
                    if (!recentCrew.contains(v)) {
                      recentCrew = [v, ...recentCrew].take(10).toList();
                    }
                    crewCtrl.clear();
                  });
                  _saveRecentCrew();
                  _changed();
                },
                child: const Text('Add'),
              ),
            ]),
            if (recentCrew.isNotEmpty) ...[
              const SizedBox(height: 8),
              const Text('Recently used', style: TextStyle(fontSize: 12, color: kMute)),
              const SizedBox(height: 4),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final n in recentCrew)
                    ActionChip(
                      label: Text(n, style: const TextStyle(fontSize: 14)),
                      onPressed: () {
                        if (!crew.contains(n)) {
                          setState(() => crew.add(n));
                          _changed();
                        }
                      },
                    ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            if (crew.isEmpty)
              const Text('No crew added.', style: TextStyle(color: kMute))
            else
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final m in crew)
                    Chip(
                      label: Text(m, style: const TextStyle(fontSize: 15)),
                      onDeleted: () {
                        setState(() => crew.remove(m));
                        _changed();
                      },
                    ),
                ],
              ),
          ]),
        ];
      case 4:
        return [_summary()];
      default:
        return [];
    }
  }

  Widget _vitalCard(int i) {
    final cs = _vitalCtrls[i];
    Widget nf(String key, String label, {bool decimal = false}) {
      final ctrl = cs[key]!;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TextField(
          controller: ctrl,
          keyboardType: decimal
              ? const TextInputType.numberWithOptions(decimal: true)
              : TextInputType.number,
          inputFormatters: [
            decimal
                ? FilteringTextInputFormatter.allow(RegExp(r'[0-9.]'))
                : FilteringTextInputFormatter.digitsOnly,
          ],
          style: const TextStyle(fontSize: 16),
          decoration: InputDecoration(
            labelText: label,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
          ),
        ),
      );
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Text('Vitals set ${i + 1}',
                style: const TextStyle(fontWeight: FontWeight.w700, color: kNavy)),
            const Spacer(),
            IconButton(
              icon: const Icon(Icons.delete_outline, color: kRed),
              onPressed: () {
                setState(() {
                  for (final x in _vitalCtrls[i].values) {
                    x.dispose();
                  }
                  _vitalCtrls.removeAt(i);
                  vitalSets.removeAt(i);
                });
                _changed();
              },
            ),
          ]),
          Row(children: [
            Expanded(child: field2(cs, 'vs_time', 'Time')),
            const SizedBox(width: 10),
            Expanded(
                child: dropdownInline(cs, 'avpu', 'AVPU', _avpuOptions)),
          ]),
          Row(children: [
            Expanded(child: nf('bp', 'BP (mmHg)')),
            const SizedBox(width: 10),
            Expanded(child: nf('pr', 'Pulse (bpm)')),
          ]),
          Row(children: [
            Expanded(child: nf('rr', 'Resp (bpm)')),
            const SizedBox(width: 10),
            Expanded(child: nf('temp', 'Temp (°C)', decimal: true)),
          ]),
          Row(children: [
            Expanded(child: nf('spo2', 'SpO2 (%)')),
            const SizedBox(width: 10),
            Expanded(
                child: dropdownInline(cs, 'gcs', 'GCS',
                    List.generate(13, (i) => '${i + 3}'))),
          ]),
        ]),
      ),
    );
  }

  Widget field2(Map<String, TextEditingController> cs, String key, String label) {
    final ctrl = cs[key]!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: ctrl,
        style: const TextStyle(fontSize: 16),
        decoration: InputDecoration(
          labelText: label,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        ),
      ),
    );
  }

  Widget dropdownInline(Map<String, TextEditingController> cs, String key,
      String label, List<String> options) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: DropdownButtonFormField<String>(
        initialValue: (cs[key]!.text).isEmpty ? null : cs[key]!.text,
        isExpanded: true,
        decoration: InputDecoration(
          labelText: label,
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        ),
        items: options
            .map((o) => DropdownMenuItem(value: o, child: Text(o, style: const TextStyle(fontSize: 16))))
            .toList(),
        onChanged: (v) {
          cs[key]!.text = v ?? '';
          _changed();
        },
      ),
    );
  }

  Widget _summary() {
    final allInjuries = [...injuries, ...customInjuries];
    final allInterventions = [...interventions, ...customInterventions];
    return section('Summary before submit', [
      _sumRow('Date', t('date').text),
      _sumRow('Time called', t('time_called').text),
      _sumRow('Time arrived', t('time_arrived').text),
      _sumRow('Place', t('place').text),
      _sumRow('Vehicle', t('vehicle').text),
      _sumRow('Name', t('name').text),
      _sumRow('Civil status', t('civil').text),
      _sumRow('Age', t('age').text),
      _sumRow('Gender', t('gender').text),
      _sumRow('Religion', t('religion').text),
      _sumRow('Address', t('address').text),
      _sumRow('Condition', t('condition').text),
      _sumRow('Injuries', allInjuries.join(', ')),
      _sumRow('Interventions', allInterventions.join(', ')),
      _sumRow('Vital sets', '${vitalSets.length}'),
      _sumRow('Hospital', t('hospital').text),
      _sumRow('Received by', t('received_by').text),
      _sumRow('Crew', crew.join(', ')),
    ]);
  }

  Widget _sumRow(String k, String v) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(
            width: 120,
            child: Text(k,
                style: const TextStyle(fontSize: 13, color: kMute, fontWeight: FontWeight.w600)),
          ),
          Expanded(
            child: Text(v.isEmpty ? '-' : v,
                style: const TextStyle(fontSize: 14, color: kNavy)),
          ),
        ]),
      );

  String _newIdempotencyKey() {
    final r = Random();
    final bytes = List<int>.generate(16, (_) => r.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    String hex(int b) => b.toRadixString(16).padLeft(2, '0');
    final h = bytes.map(hex).join();
    return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
  }

  Future<void> _saveRecentCrew() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList('pcr_recent_crew', recentCrew);
  }

  int? _toInt(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) return null;
    return int.tryParse(t);
  }

  double? _toDouble(String? v) {
    final t = (v ?? '').trim();
    if (t.isEmpty) return null;
    return double.tryParse(t);
  }

  String? _validate() {
    if (t('name').text.trim().isEmpty) {
      return 'Patient name is required.';
    }
    // ranges
    for (final vs in vitalSets) {
      final pr = int.tryParse(vs['pr'] ?? '');
      if (vs['pr']!.isNotEmpty && (pr == null || pr < 0 || pr > 300)) {
        return 'Pulse rate must be 0-300.';
      }
      final rr = int.tryParse(vs['rr'] ?? '');
      if (vs['rr']!.isNotEmpty && (rr == null || rr < 0 || rr > 200)) {
        return 'Respiratory rate must be 0-200.';
      }
      final spo2 = int.tryParse(vs['spo2'] ?? '');
      if (vs['spo2']!.isNotEmpty && (spo2 == null || spo2 < 0 || spo2 > 100)) {
        return 'SpO2 must be 0-100.';
      }
      final gcs = int.tryParse(vs['gcs'] ?? '');
      if (vs['gcs']!.isNotEmpty && (gcs == null || gcs < 3 || gcs > 15)) {
        return 'GCS must be 3-15.';
      }
      final temp = double.tryParse(vs['temp'] ?? '');
      if (vs['temp']!.isNotEmpty && (temp == null || temp < 20 || temp > 50)) {
        return 'Temperature must be 20-50.';
      }
      final age = int.tryParse(t('age').text);
      if (t('age').text.isNotEmpty && (age == null || age < 0 || age > 150)) {
        return 'Age must be 0-150.';
      }
    }
    return null;
  }

  Future<void> submit() async {
    // sync vital controllers -> maps
    for (int i = 0; i < _vitalCtrls.length; i++) {
      final cs = _vitalCtrls[i];
      final m = <String, String>{};
      cs.forEach((k, v) => m[k] = v.text);
      if (i < vitalSets.length) {
        vitalSets[i] = m;
      } else {
        vitalSets.add(m);
      }
    }
    while (vitalSets.length > _vitalCtrls.length) {
      vitalSets.removeLast();
    }
    final err = _validate();
    if (err != null) {
      showMsg(context, err);
      return;
    }
    setState(() => busy = true);
    try {
      final allInjuries = [...injuries, ...customInjuries];
      final allInterventions = [...interventions, ...customInterventions];
      final data = <String, Object?>{
        'date': t('date').text.trim(),
        'time_called': t('time_called').text.trim(),
        'time_arrived': t('time_arrived').text.trim(),
        'place': t('place').text.trim(),
        'vehicle': t('vehicle').text.trim(),
        'name': t('name').text.trim(),
        'civil': t('civil').text.trim(),
        'age': t('age').text.trim().isEmpty ? null : int.tryParse(t('age').text.trim()),
        'gender': t('gender').text.trim(),
        'religion': t('religion').text.trim(),
        'address': t('address').text.trim(),
        'condition': t('condition').text.trim(),
        'triage_tag': t('triage_tag').text.trim(),
        'signs': t('signs').text.trim(),
        'allergies': t('allergies').text.trim(),
        'medication': t('medication').text.trim(),
        'past': t('past').text.trim(),
        'intake': t('intake').text.trim(),
        'events': t('events').text.trim(),
        'remarks': t('remarks').text.trim(),
        'injuries': allInjuries,
        'interventions': allInterventions,
        'vs_time': vitalSets.isNotEmpty ? vitalSets.last['vs_time'] : t('vs_time').text.trim(),
        'bp': vitalSets.isNotEmpty ? vitalSets.last['bp'] : t('bp').text.trim(),
        'pr': _toInt(vitalSets.isNotEmpty ? vitalSets.last['pr'] : t('pr').text),
        'rr': _toInt(vitalSets.isNotEmpty ? vitalSets.last['rr'] : t('rr').text),
        'temp': _toDouble(vitalSets.isNotEmpty ? vitalSets.last['temp'] : t('temp').text),
        'spo2': _toInt(vitalSets.isNotEmpty ? vitalSets.last['spo2'] : t('spo2').text),
        'gcs': _toInt(vitalSets.isNotEmpty ? vitalSets.last['gcs'] : t('gcs').text),
        'hospital': t('hospital').text.trim(),
        'received_by': t('received_by').text.trim(),
        'endorse_time': t('endorse_time').text.trim(),
        'refusal_name': t('refusal_name').text.trim(),
        'refusal_reason': t('refusal_reason').text.trim(),
        'team_leader': t('team_leader').text.trim(),
        'crew': crew,
      };
      // include all vital sets? API only one vital sign set; keep last. But if multiple, maybe send array? API expects single. We'll send last.
      await Api.instance.submitPcr(widget.incident.id, data, idempotencyKey: _idempotencyKey);
      if (!mounted) return;
      await _clearDraft();
      // Remember that this incident already has a PCR so the responder is not
      // reminded to fill one again.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('pcr_submitted_${widget.incident.id}', true);
      final raw = prefs.getString('pending_pcr');
      if (raw != null && raw.isNotEmpty) {
        try {
          final list = (jsonDecode(raw) as List<dynamic>)
              .where((e) => !(e is Map && (e['id'] as num?)?.toInt() == widget.incident.id))
              .toList();
          await prefs.setString('pending_pcr', jsonEncode(list));
        } catch (_) {}
      }
      if (!mounted) return;
      _idempotencyKey = _newIdempotencyKey();
      showMsg(context, 'Patient care report saved.');
      Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (e) {
      if (mounted) showMsg(context, errorText(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('PCR - ${widget.incident.referenceNo}'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(36),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Row(children: [
              for (var i = 0; i < 4; i++)
                Expanded(
                  child: Container(
                    height: 6,
                    margin: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: i <= step ? kRed : const Color(0xFF3B4B73),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
            ]),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            step < 4
                ? '${_stepTitles[step]}  (step ${step + 1} of 4)'
                : 'Summary (step 5 of 5)',
            style: const TextStyle(
                fontSize: 18, fontWeight: FontWeight.w700, color: kNavy),
          ),
          const SizedBox(height: 12),
          ...pages(),
          const SizedBox(height: 8),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: step == 0 ? null : () => setState(() => step--),
                child: const Text('Back'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: step < 4
                  ? FilledButton(
                      onPressed: () => setState(() => step++),
                      child: const Text('Next'),
                    )
                  : FilledButton(
                      onPressed: busy ? null : submit,
                      child: Text(busy ? 'Saving...' : 'Submit report'),
                    ),
            ),
          ]),
        ],
      ),
    );
  }
}
