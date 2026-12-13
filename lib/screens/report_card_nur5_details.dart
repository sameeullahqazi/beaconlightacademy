import 'package:bla_flutter_app/components/app_footer.dart';
import 'package:bla_flutter_app/components/app_header.dart';
import 'package:bla_flutter_app/controllers/dashboard_controller.dart';
import 'package:bla_flutter_app/controllers/login_controller.dart';
import 'package:bla_flutter_app/services/data_sync_service.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'dart:async';

const Color navyBlue = Color(0xFF041434);
const Color goldAccent = Color(0xFFFFC107);

// Matches the web print preview's own grade-legend colors. Attendance's 2
// fields are numeric day-counts despite being tagged fieldType='grade' (see
// the class-band audit) - there's no separate 'stat' type to key off, so
// this just checks whether the value is actually one of the 5 grade codes.
const Map<String, List<Color>> _gradeColors = {
  'A+': [Color(0xFFDCFCE7), Color(0xFF166534)],
  'A': [Color(0xFFDCFCE7), Color(0xFF166534)],
  'B': [Color(0xFFDBEAFE), Color(0xFF1E40AF)],
  'C': [Color(0xFFFEF3C7), Color(0xFF92400E)],
  'U': [Color(0xFFFEE2E2), Color(0xFF991B1B)],
};

// Progress-graph band fills (lighter) and line/swatch colors (saturated) -
// same 5 grades, deliberately distinct hues per the mockup's own comment
// ("not shades of one color, so adjacent bands stay distinguishable").
const Map<String, List<Color>> _bandColors = {
  'A+': [Color(0xFFDCFCE7), Color(0xFF16A34A)],
  'A': [Color(0xFFCFFAFE), Color(0xFF0891B2)],
  'B': [Color(0xFFDBEAFE), Color(0xFF2563EB)],
  'C': [Color(0xFFFEF3C7), Color(0xFFD97706)],
  'U': [Color(0xFFFEE2E2), Color(0xFFDC2626)],
};
const Map<String, double> _gradeScore = {'A+': 95, 'A': 85, 'B': 75, 'C': 65, 'U': 45};
const List<Color> _categoryPalette = [
  Color(0xFFDB2777), // pink
  Color(0xFF9333EA), // purple
  Color(0xFF64748B), // slate
  Color(0xFFEA580C), // orange
  Color(0xFF0891B2), // teal
];

// NUR-5 (NUR/KG/1-4) - the field tree is a flat, sortIndex-ordered row list
// (see schema.sql's report_card_nur5_data comment): category/sub_category
// are rows in this same list, not columns, so grouping is a client-side
// scan - a 'category' row starts a new section (its own fieldLabel is the
// section name), subsequent rows belong to it until the next 'category' row.
class ReportCardNur5DetailsScreen extends StatefulWidget {
  final int reportCardId;
  final String studentName;
  // Drives which exam types actually get shown - see the filter note in
  // _loadData(). Nullable because older call sites or a missing/unparsed
  // class number shouldn't hide everything; null just skips filtering.
  final int? classNumber;

  const ReportCardNur5DetailsScreen(
      {super.key,
      required this.reportCardId,
      required this.studentName,
      this.classNumber});

  @override
  State<ReportCardNur5DetailsScreen> createState() =>
      _ReportCardNur5DetailsScreenState();
}

class _ReportCardNur5DetailsScreenState
    extends State<ReportCardNur5DetailsScreen> {
  bool _isLoading = true;
  List<int> _examTypeIds = [];
  Map<int, List<Map<String, dynamic>>> _rowsByExamType = {};
  Map<int, String> _examTypeLabels = {};
  // Header fields (2026-11-28) ride along on every row (see
  // getAPIReportCardNur5()'s comment) - just lifted off whichever row
  // happens to be first, same values regardless of which one is picked.
  Map<String, dynamic>? _header;
  // ✅ NEW (2026-11-28, UX experiment #1): header moved out of the scrolling
  // content into its own tab. 'grades' is the default, not 'cover' - marks
  // are what a parent opens this screen for, the header is a tap away.
  String _tab = 'grades';
  int _pageIndex = 0;
  // 'all' (every graphable category), 'overall', or one category name.
  String _graphScope = 'all';
  StreamSubscription? _syncSubscription;
  final PageController _pageController = PageController();

  @override
  void initState() {
    super.initState();
    _loadData();

    // Same gap/fix as ReportCardsListScreen's own listener - see the
    // matching comment in report_card_6plus_details.dart.
    _syncSubscription = DataSyncService.instance.stateStream.listen((state) {
      if (state == SyncState.synced) {
        if (mounted) _loadData();
      }
    });
  }

  @override
  void dispose() {
    _syncSubscription?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    final loginCtrl = Provider.of<LoginController>(context, listen: false);
    final repo = loginCtrl.getDataRepository();
    if (repo == null) return;

    // Not cached locally yet - fetch just this one card on demand. See
    // DataRepository.fetchReportCardNur5Detail() and the matching comment
    // in report_card_6plus_details.dart's _loadData().
    var rows = await repo.getReportCardNur5Data(widget.reportCardId);
    if (rows.isEmpty) {
      await repo.fetchReportCardNur5Detail(
        widget.reportCardId,
        cookies: loginCtrl.authService.cookieValue,
        userId: loginCtrl.authService.userId,
        accessToken: loginCtrl.authService.accessToken,
      );
      rows = await repo.getReportCardNur5Data(widget.reportCardId);
    }

    final rowsByExamType = <int, List<Map<String, dynamic>>>{};
    final examTypeLabels = <int, String>{};
    for (var r in rows) {
      final et = r['examTypeId'] as int;
      rowsByExamType.putIfAbsent(et, () => []).add(r);
      if (r['examTypeLabel'] != null) {
        examTypeLabels[et] = r['examTypeLabel'].toString();
      }
    }
    var examTypeIds = rowsByExamType.keys.toList()..sort();

    // ✅ NEW (2026-11-26): every report card gets empty placeholder rows
    // seeded for all 4 exam types regardless of class (see
    // report-card-new.controller.php's $join_exam_type), but which ones
    // teachers actually fill in varies by class and was never reflected
    // here - this screen used to show every exam type that merely HAD a
    // row, filled or not. Confirmed against years of real fill-rate data:
    // Nursery/KG/1/2 only ever use exam types 2 & 4 (1st/2nd Semester);
    // Class 3-5 only ever use 1 & 2 (1st Quarterly/1st Semester) - 3 & 4
    // have been entirely unused there since 2023-2024. A null classNumber
    // (older call site, unparsed value) skips filtering rather than hiding
    // everything.
    final allowedExamTypeIds = _allowedExamTypeIdsForClass(widget.classNumber);
    if (allowedExamTypeIds != null) {
      examTypeIds =
          examTypeIds.where((id) => allowedExamTypeIds.contains(id)).toList();
    }

    if (mounted) {
      setState(() {
        _examTypeIds = examTypeIds;
        _rowsByExamType = rowsByExamType;
        _examTypeLabels = examTypeLabels;
        _header = rows.isNotEmpty ? rows.first : null;
        _isLoading = false;
      });
    }
  }

  Set<int>? _allowedExamTypeIdsForClass(int? classNumber) {
    if (classNumber == null) return null;
    return classNumber < 3 ? {2, 4} : {1, 2};
  }

  // A "Progress" page only makes sense once both semesters are entered -
  // same "no point trending one data point" rule as 6+'s Annual page.
  // ✅ FIX (2026-11-28): was `_examTypeIds.length >= 2`, which only checked
  // whether 2 exam types had ANY row at all - but every report card gets
  // empty placeholder rows seeded for its allowed exam types at creation
  // time (see report-card-new.controller.php's $join_exam_type), regardless
  // of whether a teacher has filled anything in. That let the graph page
  // appear immediately after "Create", before any marks existed. Now checks
  // whether at least 2 exam types have a genuinely non-empty value in at
  // least one field.
  bool _examTypeHasData(int examTypeId) => (_rowsByExamType[examTypeId] ?? [])
      .any((r) => (r['value']?.toString().trim().isNotEmpty) ?? false);
  bool get _hasGraph => _examTypeIds.where(_examTypeHasData).length >= 2;
  int get _pageCount => _examTypeIds.length + (_hasGraph ? 1 : 0);
  bool get _isGraphPage => _isGraphPageFor(_pageIndex);
  bool _isGraphPageFor(int idx) => _hasGraph && idx == _examTypeIds.length;

  @override
  Widget build(BuildContext context) {
    final dashboardCtrl = Provider.of<DashboardController>(context);
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppHeader(
        title: "${widget.studentName} · Report Card",
        showBackButton: true,
        backgroundColor: navyBlue,
        notificationCount: dashboardCtrl.totalUnread,
        showStudentSwitcher: false,
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _examTypeIds.isEmpty
              ? const Center(child: Text("No data entered yet."))
              : Column(
                  children: [
                    // Pager above the tab bar (2026-12-09, Samee's request) -
                    // same order as 6+'s report_card_6plus_details.dart.
                    if (_tab == 'grades') _buildPager(),
                    _buildTabBar(),
                    Expanded(
                      child: _tab == 'cover'
                          ? _buildCoverTab()
                          // Real sliding swipe - same approach as 6+'s detail
                          // screen, each page reads its own index rather than
                          // the shared _pageIndex (PageView keeps neighboring
                          // pages built for the slide animation).
                          : PageView.builder(
                              controller: _pageController,
                              itemCount: _pageCount,
                              onPageChanged: (i) => setState(() => _pageIndex = i),
                              itemBuilder: (context, idx) => _isGraphPageFor(idx)
                                  ? _buildGraphContent()
                                  : _buildCategories(idx),
                            ),
                    ),
                  ],
                ),
      bottomNavigationBar: const AppFooter(),
    );
  }

  // Matches the tab-row visual style already used elsewhere in this app's
  // report card screens (navy selected label + gold underline).
  Widget _buildTabBar() {
    final tabs = [
      ['cover', 'Main'],
      ['grades', 'Grades'],
    ];
    return Container(
      color: Colors.white,
      child: Row(
        children: tabs.map((t) {
          final selected = _tab == t[0];
          return Expanded(
            child: InkWell(
              onTap: () => setState(() => _tab = t[0]),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 14),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                        color: selected ? goldAccent : Colors.transparent, width: 3),
                  ),
                ),
                child: Text(
                  t[1],
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                    color: selected ? navyBlue : Colors.grey,
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  // The header is the same regardless of exam type, so unlike the Grades
  // tab there's no pager/swipe here - just a single static view. Aligned
  // top-center (not a bare Padding) since the caller wraps this in
  // Expanded, which always gives a tight height - without this, the card
  // would stretch to fill it regardless of its own content size.
  Widget _buildCoverTab() {
    if (_header == null) {
      return const Center(child: Text("No data entered yet."));
    }
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: _buildHeaderCard(),
      ),
    );
  }

  void _goToPage(int newIndex) {
    if (newIndex < 0 || newIndex > _pageCount - 1) return;
    _pageController.animateToPage(newIndex,
        duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
  }

  // Matches 6+'s _buildHeaderCard() exactly (same field set, same layout) -
  // see report_card_6plus_details.dart's matching comment for the web
  // print-preview source these fields mirror.
  // ✅ CHANGED (2026-12-09): rows used to be spread via spaceEvenly across
  // the whole Main tab's height - now packed near the top with a fixed,
  // deliberate gap, divider lines between rows for structure, and the
  // value column in the app's navy brand color instead of plain near-black.
  Widget _buildHeaderCard() {
    final h = _header!;
    final classAndBranch =
        '${h['classNumber'] ?? ''}${h['section'] ?? ''} ${h['branch'] ?? ''}'.trim();
    final rows = [
      ['Name', h['studentName']?.toString()],
      ["Father's Name", h['fathersName']?.toString()],
      ['GR Number', h['grNo']?.toString()],
      ['Class Roll Number', h['rollNo']?.toString()],
      ['Class', classAndBranch],
      ['Class Teacher', h['classTeacher']?.toString()],
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.06), blurRadius: 5, offset: const Offset(0, 2)),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: rows.asMap().entries.map((entry) {
          final isLast = entry.key == rows.length - 1;
          final r = entry.value;
          final value = (r[1] == null || r[1]!.trim().isEmpty) ? '-' : r[1]!;
          return Container(
            padding: const EdgeInsets.symmetric(vertical: 13),
            decoration: isLast
                ? null
                : const BoxDecoration(
                    border: Border(bottom: BorderSide(color: Color(0xFFF1F2F4)))),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 136,
                  child: Text(r[0]!,
                      style: const TextStyle(fontSize: 14.5, color: Color(0xFF4B5563))),
                ),
                Expanded(
                  child: Text(value,
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600, color: navyBlue)),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  // ✅ FIX (2026-11-28): for Class 3-5 (allowedExamTypeIds {1,2}), the web
  // admin's own legacy template hardcodes these as "1st/2nd Semester" for
  // display, regardless of exam_types.name (which literally says "1st
  // Quarterly"/"1st Semester" for ids 1/2) - those are the two periods
  // actually used for this band in practice (see the 11/26 exam-type
  // filter fix's own research). Nursery/KG/1/2 (ids {2,4}) already have
  // correct real names from the server, left untouched.
  String _displayLabel(int examTypeId) {
    final classNumber = widget.classNumber;
    if (classNumber != null && classNumber >= 3) {
      if (examTypeId == 1) return '1st Semester';
      if (examTypeId == 2) return '2nd Semester';
    }
    return _examTypeLabels[examTypeId] ?? 'Exam $examTypeId';
  }

  Widget _buildPager() {
    final label = _isGraphPage ? 'Progress' : _displayLabel(_examTypeIds[_pageIndex]);
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.chevron_left),
            onPressed: _pageIndex > 0 ? () => _goToPage(_pageIndex - 1) : null,
          ),
          Expanded(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  fontSize: 18.5, fontWeight: FontWeight.bold, color: navyBlue),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.chevron_right),
            onPressed: _pageIndex < _pageCount - 1 ? () => _goToPage(_pageIndex + 1) : null,
          ),
        ],
      ),
    );
  }

  // Scan-group one exam type's flat row list into [{name, items}] sections -
  // extracted so the progress graph can compute per-category grade averages
  // across exam types using the exact same grouping as the Score display.
  List<Map<String, dynamic>> _sectionsForExamType(int examTypeId) {
    final rows = List<Map<String, dynamic>>.from(_rowsByExamType[examTypeId] ?? [])
      ..sort((a, b) =>
          ((a['sortIndex'] as int?) ?? 0).compareTo((b['sortIndex'] as int?) ?? 0));

    // Scan-group by fieldType: 'category'/'sub_category' rows start new
    // sections rather than being displayed as data rows themselves.
    final sections = <Map<String, dynamic>>[];
    Map<String, dynamic>? currentSection;
    for (var r in rows) {
      final fieldType = r['fieldType']?.toString();
      if (fieldType == 'category') {
        currentSection = {'name': r['fieldLabel'], 'items': <Map<String, dynamic>>[]};
        sections.add(currentSection);
      } else if (fieldType == 'sub_category') {
        currentSection?['items'].add({'isSubHeader': true, 'label': r['fieldLabel']});
      } else {
        currentSection?['items'].add({
          'isSubHeader': false,
          'fieldType': fieldType,
          'label': r['fieldLabel'],
          'value': r['value'],
          'isRtl': r['isRtl'] == 1,
        });
      }
    }
    return sections;
  }

  Widget _buildCategories(int pageIdx) {
    final sections = _sectionsForExamType(_examTypeIds[pageIdx]);
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // ✅ CHANGED (2026-11-28, UX experiment #1): header moved to its own
        // "Name" tab instead of scrolling inline here - see _buildNameTab().
        ...sections.map((sec) {
        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            // Shadowy separation from the page background, matching the
            // enhanced mockup - previously these cards had none at all.
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.08),
                  blurRadius: 6,
                  offset: const Offset(0, 2)),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: double.infinity,
                color: navyBlue,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
                // Left gold accent bar + larger bold WHITE text (was gold
                // text, no accent bar) - matches the enhanced mockup's more
                // prominent category header.
                child: Row(
                  children: [
                    Container(
                      width: 4,
                      height: 18,
                      decoration: BoxDecoration(
                          color: goldAccent, borderRadius: BorderRadius.circular(2)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(sec['name']?.toString() ?? '',
                          style: const TextStyle(
                              color: Colors.white, fontWeight: FontWeight.bold, fontSize: 17)),
                    ),
                  ],
                ),
              ),
              ...(sec['items'] as List<Map<String, dynamic>>).map((item) {
                if (item['isSubHeader'] == true) {
                  return Container(
                    width: double.infinity,
                    color: const Color(0xFFE8ECF3),
                    padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
                    child: Text(item['label']?.toString() ?? '',
                        style: const TextStyle(
                            color: navyBlue,
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            letterSpacing: 0.3)),
                  );
                }

                final fieldType = item['fieldType']?.toString();
                final isRtl = item['isRtl'] == true;
                final label = item['label']?.toString() ?? '';
                final value = item['value']?.toString();
                final hasValue = value != null && value.trim().isNotEmpty;

                // remarks/conclusion items (free-text narrative) get their
                // own full-width paragraph below the label, same as the
                // mockup's narrative treatment - squeezing them into the
                // label+pill row (like grade items) is what was causing
                // the excessive label wrapping flagged in review.
                if (fieldType == 'remarks' || fieldType == 'conclusion') {
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: const BoxDecoration(
                        border: Border(bottom: BorderSide(color: Color(0xFFF1F2F4)))),
                    child: Directionality(
                      textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (label.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(label,
                                  style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.bold,
                                      color: navyBlue)),
                            ),
                          Text(hasValue ? value : '-',
                              style: const TextStyle(
                                  fontSize: 15.5, height: 1.5, color: Color(0xFF374151))),
                        ],
                      ),
                    ),
                  );
                }

                // grade vs. plain stat (Attendance's day-counts are tagged
                // fieldType='grade' too, so this keys off the actual value
                // rather than fieldType - see the comment on _gradeColors).
                final gradeColors = hasValue ? _gradeColors[value] : null;
                final badgeBg = gradeColors?[0] ?? const Color(0xFFEEF0F3);
                final badgeColor = gradeColors?[1] ?? const Color(0xFF374151);

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  decoration: const BoxDecoration(
                      border: Border(bottom: BorderSide(color: Color(0xFFF1F2F4)))),
                  child: Directionality(
                    textDirection: isRtl ? TextDirection.rtl : TextDirection.ltr,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          child: Text(label, style: const TextStyle(fontSize: 15.5)),
                        ),
                        const SizedBox(width: 12),
                        Container(
                          constraints: const BoxConstraints(minWidth: 40),
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                              color: badgeBg, borderRadius: BorderRadius.circular(8)),
                          child: Text(hasValue ? value : '-',
                              style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  color: badgeColor)),
                        ),
                      ],
                    ),
                  ),
                );
              }),
            ],
          ),
        );
        }),
      ],
    );
  }

  // Progress graph (own page, once both exam types are entered) - one line
  // per graphable category plus an always-available "Overall" combined
  // average, letter grades mapped to a numeric score for plotting. Only
  // categories whose items are REAL letter grades can be plotted -
  // Attendance is tagged fieldType='grade' too but holds numeric day-counts
  // (see _gradeColors' own comment), and purely narrative categories
  // (Social Skills, English, Urdu, Mathematics for this class band) have
  // nothing numeric at all - both correctly excluded by checking the actual
  // value against _gradeScore rather than trusting fieldType alone.
  Widget _buildGraphContent() {
    final sectionsByExamType = {
      for (var et in _examTypeIds) et: _sectionsForExamType(et),
    };

    // Category name -> [avg score per exam type, in _examTypeIds order].
    final categoryNames = <String>[];
    final categorySeries = <String, List<double>>{};
    for (var et in _examTypeIds) {
      for (var sec in sectionsByExamType[et]!) {
        final name = sec['name']?.toString() ?? '';
        final items = (sec['items'] as List<Map<String, dynamic>>)
            .where((i) => i['isSubHeader'] != true);
        final scores = items
            .map((i) => _gradeScore[i['value']?.toString()])
            .whereType<double>()
            .toList();
        if (scores.isEmpty) continue; // not a graphable category this term
        if (!categorySeries.containsKey(name)) {
          categoryNames.add(name);
          categorySeries[name] = List.filled(_examTypeIds.length, 0);
        }
        final avg = scores.reduce((a, b) => a + b) / scores.length;
        categorySeries[name]![_examTypeIds.indexOf(et)] = avg;
      }
    }

    final overallSeries = List.generate(_examTypeIds.length, (i) {
      final vals = categoryNames.map((c) => categorySeries[c]![i]).toList();
      return vals.isEmpty ? 0.0 : vals.reduce((a, b) => a + b) / vals.length;
    });

    final categoryColors = <String, Color>{};
    for (var i = 0; i < categoryNames.length; i++) {
      categoryColors[categoryNames[i]] = _categoryPalette[i % _categoryPalette.length];
    }

    final seriesToPlot = <String, List<double>>{'overall': overallSeries};
    if (_graphScope == 'all') {
      seriesToPlot.addAll(categorySeries);
    } else if (_graphScope != 'overall' && categorySeries.containsKey(_graphScope)) {
      seriesToPlot[_graphScope] = categorySeries[_graphScope]!;
    }

    final xLabels = _examTypeIds
        .map((et) => _displayLabel(et).replaceAll(' Semester', ' Sem.'))
        .toList();

    if (categoryNames.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(14),
        child: Center(child: Text("No gradable categories to plot yet.")),
      );
    }

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: Colors.white, borderRadius: BorderRadius.circular(12)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _buildGraphChip('All', 'all', navyBlue),
                  _buildGraphChip('Overall', 'overall', navyBlue),
                  ...categoryNames.map(
                      (c) => _buildGraphChip(c, c, categoryColors[c]!)),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 190,
                width: double.infinity,
                child: CustomPaint(
                  painter: _NurGraphPainter(
                    series: seriesToPlot,
                    seriesColors: {'overall': navyBlue, ...categoryColors},
                    xLabels: xLabels,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Only categories with letter grades can be plotted - purely narrative or numeric (Attendance) categories have nothing to graph.',
                style: TextStyle(fontSize: 11.5, color: Color(0xFF9CA3AF), height: 1.4),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildGraphChip(String label, String scopeValue, Color dotColor) {
    final selected = _graphScope == scopeValue;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: () => setState(() => _graphScope = scopeValue),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: selected ? navyBlue : Colors.white,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: selected ? navyBlue : const Color(0xFFE5E7EB), width: 1.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Text(label,
                style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: selected ? Colors.white : const Color(0xFF374151))),
          ],
        ),
      ),
    );
  }
}

// Same line/dot drawing as 6+'s _GraphPainter, plus the 5 horizontal
// grade-band background fills and letter-grade y-axis labels from the
// mockup (A+ 90-100, A 80-90, B 70-80, C 60-70, U 40-60 - band edges match
// _gradeScore's own values, not arbitrary round numbers).
class _NurGraphPainter extends CustomPainter {
  final Map<String, List<double>> series;
  final Map<String, Color> seriesColors;
  final List<String> xLabels;

  _NurGraphPainter({required this.series, required this.seriesColors, required this.xLabels});

  @override
  void paint(Canvas canvas, Size size) {
    const left = 40.0, top = 10.0, bottom = 160.0;
    final right = size.width - 6;
    final n = xLabels.length;
    double xAt(int i) => n <= 1 ? (left + right) / 2 : left + (i * (right - left)) / (n - 1);
    double yAt(double v) => bottom - ((v - 40) / 60) * (bottom - top);

    const bandEdges = [100.0, 90.0, 80.0, 70.0, 60.0, 40.0];
    const bandGrades = ['A+', 'A', 'B', 'C', 'U'];
    for (var i = 0; i < bandGrades.length; i++) {
      final fill = _bandColors[bandGrades[i]]![0];
      final rect = Rect.fromLTRB(left, yAt(bandEdges[i]), right, yAt(bandEdges[i + 1]));
      canvas.drawRect(rect, Paint()..color = fill);
    }

    final gridPaint = Paint()
      ..color = Colors.white
      ..strokeWidth = 1;
    for (var edge in bandEdges) {
      final y = yAt(edge);
      canvas.drawLine(Offset(left, y), Offset(right, y), gridPaint);
    }

    for (var i = 0; i < bandGrades.length; i++) {
      final grade = bandGrades[i];
      final y = (yAt(bandEdges[i]) + yAt(bandEdges[i + 1])) / 2 + 4;
      final tp = TextPainter(
        text: TextSpan(
            text: grade,
            style: TextStyle(
                fontSize: 13, fontWeight: FontWeight.w800, color: _bandColors[grade]![1])),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(left + 6, y - tp.height / 2));
    }

    final xLabelStyle = TextStyle(fontSize: 10, fontWeight: FontWeight.w600, color: Colors.grey.shade700);
    for (var i = 0; i < xLabels.length; i++) {
      final tp = TextPainter(
        text: TextSpan(text: xLabels[i], style: xLabelStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 70);
      tp.paint(canvas, Offset(xAt(i) - tp.width / 2, bottom + 6));
    }

    series.forEach((key, vals) {
      final color = seriesColors[key] ?? Colors.grey;
      final isOverall = key == 'overall';
      final linePaint = Paint()
        ..color = color
        ..strokeWidth = isOverall ? 3.5 : 2.2
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;

      final path = Path();
      for (var i = 0; i < vals.length; i++) {
        final pt = Offset(xAt(i), yAt(vals[i]));
        if (i == 0) {
          path.moveTo(pt.dx, pt.dy);
        } else {
          path.lineTo(pt.dx, pt.dy);
        }
      }
      canvas.drawPath(path, linePaint);

      final dotPaint = Paint()..color = color;
      for (var i = 0; i < vals.length; i++) {
        canvas.drawCircle(Offset(xAt(i), yAt(vals[i])), 2.8, dotPaint);
      }
    });
  }

  @override
  bool shouldRepaint(covariant _NurGraphPainter oldDelegate) {
    return oldDelegate.series != series || oldDelegate.xLabels != xLabels;
  }
}
