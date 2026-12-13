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

// Cycling palette for the progress-graph's per-subject lines/chips - not a
// name->color map like the mockup's SUBJECT_COLORS, since real subjects
// vary per class/board (confirmed in the scoping audit: electives differ
// per student from class 9 up). Assigned by each subject's position in the
// sorted subject list instead, so it's stable across a single report card's
// renders without needing to know subject names in advance.
const List<Color> _graphPalette = [
  Color(0xFF2563EB), // blue
  Color(0xFFEA580C), // orange
  Color(0xFF16A34A), // green
  Color(0xFF9333EA), // purple
  Color(0xFF0891B2), // teal
  Color(0xFFCA8A04), // amber
  Color(0xFFDB2777), // pink
  Color(0xFFDC2626), // red
];

// report_cards' gen_behavior/punctuality/academic_potential/
// class_participation/creativity columns are a raw MySQL
// enum('avg','good','vgood') - matches the web preview's own display text
// exactly (views/report-card-preview.view.php), not just capitalized.
String _displayRating(String? raw) {
  switch (raw) {
    case 'vgood':
      return 'Very Good';
    case 'good':
      return 'Good';
    case 'avg':
      return 'Average';
    default:
      return raw ?? '-';
  }
}

// A recording slip row can exist for a subject/exam type before any marks
// are actually entered - the backend then sends "" rather than null for
// maxMarks/marksObtained (see ReportCard::getMaxAndObtainedMarks()). Treat
// that (or any other non-numeric value) as 0, same as the null case.
num _safeNum(dynamic v) {
  if (v is num) return v;
  if (v is String) return num.tryParse(v) ?? 0;
  return 0;
}

// Same blank-string case, but for display cells - show '-' so an ungraded
// cell doesn't read as a real zero score.
String _displayMarks(dynamic v) {
  if (v == null) return '-';
  if (v is String && num.tryParse(v) == null) return '-';
  return v.toString();
}

// [background, text] pair per rating - same palette as the NUR-5 grade
// pills (_gradeColors in report_card_nur5_details.dart) for visual
// consistency across the two report card types: best tier green, mid blue,
// lower amber. Any value outside the known enum (e.g. a raw/unmapped
// string, or null) falls back to neutral grey rather than guessing a tier.
List<Color> _ratingColors(String? raw) {
  switch (raw) {
    case 'vgood':
      return [const Color(0xFFDCFCE7), const Color(0xFF166534)];
    case 'good':
      return [const Color(0xFFDBEAFE), const Color(0xFF1E40AF)];
    case 'avg':
      return [const Color(0xFFFEF3C7), const Color(0xFF92400E)];
    default:
      return [const Color(0xFFF3F4F6), const Color(0xFF374151)];
  }
}

// Score-tab coloring (not the rating pills above) - simplified from an
// earlier 4-tier version (A+/A/B/C each their own color) down to 3, per
// live feedback that 4 competing colors read as cluttered: red for failed,
// green for a strong 80%+, everything else stays a plain dim neutral so
// only the two ends of the scale actually draw the eye. `failed` always
// wins regardless of pct (passing_marks is a separate, per-subject
// percentage - see the comment on its use in _buildScoreTab() - so a
// technically-high pct can still be a fail if the passing bar for that
// subject is set higher).
Color _scoreColor(double pct, bool failed) {
  if (failed) return const Color(0xFFDC2626);
  if (pct >= 80) return const Color(0xFF16A34A);
  return const Color(0xFF4B5563);
}

class ReportCard6PlusDetailsScreen extends StatefulWidget {
  final int reportCardId;
  final String studentName;

  const ReportCard6PlusDetailsScreen(
      {super.key, required this.reportCardId, required this.studentName});

  @override
  State<ReportCard6PlusDetailsScreen> createState() =>
      _ReportCard6PlusDetailsScreenState();
}

class _ReportCard6PlusDetailsScreenState
    extends State<ReportCard6PlusDetailsScreen> {
  bool _isLoading = true;
  Map<String, dynamic>? _header;
  // One entry per real (non-annual) exam type that has at least one mark
  // entered, in order - the "Annual" page only appears once 2+ exist,
  // mirroring the approved mockup's rule.
  List<Map<String, dynamic>> _summaryByExamType = [];
  Map<int, List<Map<String, dynamic>>> _marksByExamType = {};
  int _pageIndex = 0;
  String _tab = 'score';
  // 'all' (every subject), 'overall' (combined %), or one subject's name.
  String _graphScope = 'all';
  StreamSubscription? _syncSubscription;
  final PageController _pageController = PageController();

  @override
  void initState() {
    super.initState();
    _loadData();

    // Same gap/fix as ReportCardsListScreen's own listener - an already-open
    // detail screen (e.g. a parent mid-view when a correction lands) used to
    // only pick up a sync's changes on next initState() or pull-to-refresh.
    _syncSubscription = DataSyncService.instance.stateStream.listen((state) {
      if (state == SyncState.synced) {
        // A sync landing here can change which exam types exist (e.g. an
        // admin hiding/unhiding one - see data_repository.dart's
        // syncReportCard6PlusDetails()), which can shrink _pageCount out
        // from under whatever page is currently showing. Route this through
        // the loading state (same spinner the first load uses) rather than
        // swapping page content instantly under the user.
        if (mounted) {
          setState(() => _isLoading = true);
          _loadData();
        }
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

    // Not cached locally yet (e.g. opened straight from a report_card_
    // available push before the next regular sync got to it) - fetch just
    // this one card on demand instead of waiting. See DataRepository.
    // syncReportCard6PlusDetails()'s reportCardId param.
    var header = await repo.getReportCard6PlusHeader(widget.reportCardId);
    if (header == null) {
      await repo.syncReportCard6PlusDetails(
        loginCtrl.authService.cookieValue,
        userId: loginCtrl.authService.userId,
        accessToken: loginCtrl.authService.accessToken,
        reportCardId: widget.reportCardId,
      );
      header = await repo.getReportCard6PlusHeader(widget.reportCardId);
    }
    final marks = await repo.getReportCard6PlusMarks(widget.reportCardId);
    final summary = await repo.getReportCard6PlusSummary(widget.reportCardId);

    final marksByExamType = <int, List<Map<String, dynamic>>>{};
    for (var m in marks) {
      final et = m['examTypeId'] as int;
      marksByExamType.putIfAbsent(et, () => []).add(m);
    }

    // Only exam types with at least one mark entered count as "entered",
    // same rule the mockup's "Exams entered" tweak demonstrated.
    final enteredExamTypes = summary
        .where((s) => s['isAnnual'] == 0 && marksByExamType.containsKey(s['examTypeId']))
        .toList()
      ..sort((a, b) => (a['examTypeId'] as int).compareTo(b['examTypeId'] as int));

    if (mounted) {
      // A resync can shrink the exam-type set (see the sync listener's
      // comment above) - clamp so a page index left over from before the
      // reload can't point past the end of the new, possibly-shorter pager.
      final newPageCount = enteredExamTypes.length + (enteredExamTypes.length >= 2 ? 2 : 0);
      final clampedIndex =
          newPageCount == 0 ? 0 : _pageIndex.clamp(0, newPageCount - 1);
      setState(() {
        _header = header;
        _summaryByExamType = enteredExamTypes;
        _marksByExamType = marksByExamType;
        _pageIndex = clampedIndex;
        _isLoading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_pageController.hasClients && _pageController.page?.round() != clampedIndex) {
          _pageController.jumpToPage(clampedIndex);
        }
      });
    }
  }

  bool get _hasAnnual => _summaryByExamType.length >= 2;
  // ✅ CHANGED (2026-11-28, UX experiment #1): Graph is no longer a tab
  // within the Annual page - it's its own page, one swipe past Annual.
  // Still gated on _hasAnnual (same condition the old graph tab used - a
  // single exam type has nothing to trend).
  int get _pageCount => _summaryByExamType.length + (_hasAnnual ? 2 : 0);
  bool get _isAnnualPage => _isAnnualPageFor(_pageIndex);
  bool _isAnnualPageFor(int idx) => _hasAnnual && idx == _summaryByExamType.length;
  bool _isGraphPageFor(int idx) => _hasAnnual && idx == _summaryByExamType.length + 1;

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
          : _summaryByExamType.isEmpty
              ? const Center(child: Text("No marks entered yet."))
              : Column(
                  children: [
                    // Pager above the tab bar (2026-12-09, Samee's request) -
                    // same order as NUR-5's report_card_nur5_details.dart.
                    // Cover is exam-type independent (same header regardless
                    // of page), so the pager doesn't apply while viewing it.
                    if (_tab != 'cover') _buildPager(),
                    _buildTabBar(),
                    Expanded(
                      child: _tab == 'cover'
                          ? _buildCoverTab()
                          // Real sliding swipe (not just an instant content
                          // swap) - each page reads its OWN index rather than
                          // the shared _pageIndex, since PageView keeps
                          // neighboring pages built for the slide animation.
                          : PageView.builder(
                              controller: _pageController,
                              itemCount: _pageCount,
                              onPageChanged: (i) => setState(() => _pageIndex = i),
                              itemBuilder: (context, idx) => _isGraphPageFor(idx)
                                  ? _buildGraphTab(idx)
                                  : _buildTabContent(idx),
                            ),
                    ),
                  ],
                ),
      bottomNavigationBar: const AppFooter(),
    );
  }

  void _goToPage(int newIndex) {
    if (newIndex < 0 || newIndex > _pageCount - 1) return;
    _pageController.animateToPage(newIndex,
        duration: const Duration(milliseconds: 280), curve: Curves.easeOut);
  }

  Widget _buildPager() {
    final examName = _isGraphPageFor(_pageIndex)
        ? 'Progress'
        : _isAnnualPage
            ? 'Annual Examination'
            : (_examTypeLabelFor(_summaryByExamType[_pageIndex]['examTypeId'] as int) ?? '');
    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.chevron_left),
                onPressed: _pageIndex > 0 ? () => _goToPage(_pageIndex - 1) : null,
              ),
              Expanded(
                child: Column(
                  children: [
                    Text(examName,
                        style: const TextStyle(
                            fontSize: 18.5, fontWeight: FontWeight.bold, color: navyBlue)),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: List.generate(_pageCount, (i) {
                        return Container(
                          margin: const EdgeInsets.symmetric(horizontal: 2),
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: i == _pageIndex
                                ? navyBlue
                                : const Color(0xFFD1D5DB),
                          ),
                        );
                      }),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.chevron_right),
                onPressed:
                    _pageIndex < _pageCount - 1 ? () => _goToPage(_pageIndex + 1) : null,
              ),
            ],
          ),
        ),
        // Matches the mockup's hint banner under the pager.
        if (_pageCount > 1)
          Container(
            width: double.infinity,
            color: const Color(0xFFFFFBEB),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Text(
              _hasAnnual
                  ? '← Swipe for next exam type → · Annual page appears once 2+ are entered'
                  : '← Swipe for next exam type →',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF92400E)),
            ),
          ),
      ],
    );
  }

  String? _examTypeLabelFor(int examTypeId) {
    final marks = _marksByExamType[examTypeId];
    if (marks == null || marks.isEmpty) return null;
    return marks.first['examTypeLabel'] as String?;
  }

  Widget _buildTabBar() {
    // ✅ CHANGED (2026-11-28, UX experiment #1): Cover added as the first
    // tab (header info, exam-type independent); Graph removed - it's now a
    // swipeable page past Annual instead (see _isGraphPageFor()).
    final tabs = ['cover', 'score', 'summary', 'remarks'];
    final labels = {
      'cover': 'Main',
      'score': 'Marks',
      'summary': 'Summary',
      'remarks': 'Remarks',
    };
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Row(
        children: tabs.map((t) {
          final active = _tab == t;
          // "3D" pill look for the active tab - solid navy fill + white
          // text + a gold strip underneath, instead of the previous plain
          // underline-only treatment, per the enhanced mockup.
          return Expanded(
            child: InkWell(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
              onTap: () => setState(() => _tab = t),
              child: Container(
                margin: const EdgeInsets.symmetric(horizontal: 2),
                padding: const EdgeInsets.symmetric(vertical: 10),
                decoration: BoxDecoration(
                  color: active ? navyBlue : Colors.transparent,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(8)),
                  border: Border(
                    bottom: BorderSide(
                        color: active ? goldAccent : Colors.transparent, width: 3),
                  ),
                ),
                child: Text(
                  labels[t]!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.bold,
                      color: active ? Colors.white : Colors.grey),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildTabContent(int pageIdx) {
    if (_tab == 'score') return _buildScoreTab(pageIdx);
    if (_tab == 'summary') return _buildSummaryTab(pageIdx);
    return _buildRemarksTab(pageIdx);
  }

  // Matches the web print preview's own header fields exactly (Name,
  // Father's Name, GR Number, Class Roll Number, Branch, Class, Section,
  // Class Teacher) - see views/report-card-preview.view.php.
  // ✅ CHANGED (2026-12-09): rows used to be spread via spaceEvenly across
  // the whole Cover/Main tab's height (Samee: "spacing between the field
  // rows is a bit too much") - now packed near the top with a fixed,
  // deliberate gap, divider lines between rows for structure, and the
  // value column in the app's navy brand color instead of plain near-black.
  Widget _buildHeaderCard() {
    final h = _header!;
    // Class + Branch merged into one row ("7A Gulshan") rather than two
    // separate rows for what reads as a single piece of information.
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

  // ✅ CHANGED (2026-12-09): no longer forced to fill the full tab height
  // (that's what was spreading the rows apart edge-to-edge) - the card now
  // sizes to its own content, same as the other tabs. Still wrapped in
  // Expanded by the caller (so it can share layout space with the tab
  // bar/pager above it), so this needs an explicit top alignment - an
  // Expanded child is always given a tight height, and a bare Padding
  // would otherwise stretch the card to fill it regardless of the
  // Column's own mainAxisSize.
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

  Widget _buildScoreTab(int pageIdx) {
    final isAnnual = _isAnnualPageFor(pageIdx);
    List<Map<String, dynamic>> rows;
    List<String> headers;
    double totalMax = 0;
    double totalObt = 0;
    bool annualAnyFailed = false;
    if (isAnnual) {
      // Sum obtained/max across all entered exam types, per subject.
      // passingMarks is a PASSING PERCENTAGE (e.g. "50.0" means 50%), not an
      // absolute marks value - confirmed against the real "failed" check in
      // helpers/ajax-recording-slip-details.php:224/241 (`passing_marks >
      // (obtained/max)*100`), labeled "Passing Percentage" on the recording
      // slip screen that actually sets it. Summing a percentage across exam
      // types would be meaningless, so this takes the highest (most
      // conservative) passing percentage seen for that subject instead.
      final bySubject = <int, Map<String, dynamic>>{};
      for (var et in _summaryByExamType) {
        final marks = _marksByExamType[et['examTypeId']] ?? [];
        for (var m in marks) {
          final sid = m['subjectId'] as int;
          final entry = bySubject.putIfAbsent(sid,
              () => {'subjectName': m['subjectName'], 'obt': 0.0, 'max': 0.0, 'passingPct': 0.0});
          entry['obt'] = (entry['obt'] as double) + _safeNum(m['obtainedMarks']).toDouble();
          entry['max'] = (entry['max'] as double) + _safeNum(m['maxMarks']).toDouble();
          final thisPassingPct = _safeNum(m['passingMarks']).toDouble();
          if (thisPassingPct > (entry['passingPct'] as double)) {
            entry['passingPct'] = thisPassingPct;
          }
        }
      }
      for (var e in bySubject.values) {
        totalMax += e['max'] as double;
        totalObt += e['obt'] as double;
      }
      rows = bySubject.values.map((e) {
        final pct = e['max'] > 0 ? (e['obt'] / e['max'] * 100) : 0.0;
        return {
          'subjectName': e['subjectName'],
          'col1': '${pct.toStringAsFixed(1)}%',
          'col2': pct >= 90
              ? 'A+'
              : pct >= 80
                  ? 'A'
                  : pct >= 70
                      ? 'B'
                      : pct >= 60
                          ? 'C'
                          : 'D',
          'pct': pct,
          'failed': (e['passingPct'] as double) > pct,
        };
      }).toList();
      headers = ['%', 'GRADE'];
      annualAnyFailed = rows.any((r) => r['failed'] == true);
    } else {
      final examTypeId = _summaryByExamType[pageIdx]['examTypeId'] as int;
      final marks = _marksByExamType[examTypeId] ?? [];
      rows = marks.map((m) {
        final max = _safeNum(m['maxMarks']).toDouble();
        final obt = _safeNum(m['obtainedMarks']).toDouble();
        final passingPct = _safeNum(m['passingMarks']).toDouble();
        final pct = max > 0 ? (obt / max * 100) : 0.0;
        totalMax += max;
        totalObt += obt;
        return {
          'subjectName': m['subjectName'],
          'max': _displayMarks(m['maxMarks']),
          'col1': _displayMarks(m['obtainedMarks']),
          'col2': _displayMarks(m['highestMarks']),
          'pct': pct,
          'failed': passingPct > pct,
        };
      }).toList();
      headers = ['MAX', 'OBT.', 'HIGHEST'];
    }

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // ✅ CHANGED (2026-11-28, UX experiment #1): header moved to its own
        // Cover tab instead of scrolling inline here - see _buildCoverTab().
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(12),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withOpacity(0.06),
                  blurRadius: 5,
                  offset: const Offset(0, 2)),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              Container(
                color: navyBlue,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                child: Row(
                  children: [
                    const Expanded(
                        flex: 2,
                        child: Text('SUBJECT',
                            style: TextStyle(
                                color: goldAccent,
                                fontWeight: FontWeight.bold,
                                fontSize: 13.5))),
                    for (var h in headers)
                      Expanded(
                          child: Text(h,
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                  color: goldAccent,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13.5))),
                  ],
                ),
              ),
              ...rows.asMap().entries.map((entry) {
                final i = entry.key;
                final r = entry.value;
                final failed = r['failed'] == true;
                final pct = (r['pct'] as num?)?.toDouble() ?? 0;
                final scoreColor = _scoreColor(pct, failed);
                // Grade-tier colored, slightly larger than the surrounding
                // table text - this is the student's own score, the number
                // the row exists to show.
                final obtStyle = TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.bold,
                  color: scoreColor,
                );
                // Annual page's col2 is this subject's own grade letter (so
                // it gets the same tier color) - regular pages' col2 is the
                // class HIGHEST (someone else's score), which stays neutral.
                final col2Style = isAnnual
                    ? TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold, color: scoreColor)
                    : const TextStyle(fontSize: 14);
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  // Zebra-striped rows, matching the mockup - color folded
                  // into the decoration since Container disallows both.
                  decoration: BoxDecoration(
                      color: i % 2 == 0 ? Colors.white : const Color(0xFFFAFBFC),
                      border: const Border(
                          bottom: BorderSide(color: Color(0xFFF1F2F4)))),
                  child: Row(
                    children: [
                      Expanded(
                          flex: 2,
                          child: Text(r['subjectName']?.toString() ?? '',
                              style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF111827)))),
                      if (r.containsKey('max'))
                        Expanded(
                            child: Text(r['max'].toString(),
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                    fontSize: 14, color: Color(0xFF6B7280)))),
                      Expanded(
                          child: Text(r['col1'].toString(),
                              textAlign: TextAlign.right, style: obtStyle)),
                      Expanded(
                          child: Text(r['col2'].toString(),
                              textAlign: TextAlign.right, style: col2Style)),
                    ],
                  ),
                );
              }),
              // Grand Total row only on regular exam-type pages - the Annual
              // page replaces it with the Annual %/Result stat cards below,
              // matching the mockup (summing a %age across exam types in a
              // table row doesn't read as a meaningful "total").
              if (!isAnnual)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  // Light blue-lavender, matching the enhanced mockup (was
                  // plain grey) - same family as NUR-5's sub-category bg.
                  color: const Color(0xFFE8ECF3),
                  child: Row(
                    children: [
                      const Expanded(
                          flex: 2,
                          child: Text('TOTAL',
                              style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: navyBlue))),
                      Expanded(
                          child: Text(
                              totalMax == totalMax.roundToDouble()
                                  ? totalMax.toInt().toString()
                                  : totalMax.toString(),
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: navyBlue))),
                      Expanded(
                          child: Text(
                              totalObt == totalObt.roundToDouble()
                                  ? totalObt.toInt().toString()
                                  : totalObt.toString(),
                              textAlign: TextAlign.right,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 14,
                                  color: navyBlue))),
                      const Expanded(child: SizedBox.shrink()),
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (isAnnual) ...[
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _buildAnnualStatCard(
                  label: 'ANNUAL %',
                  value:
                      '${(totalMax > 0 ? (totalObt / totalMax * 100) : 0).toStringAsFixed(1)}%',
                  valueColor: navyBlue,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _buildAnnualStatCard(
                  label: 'RESULT',
                  value: annualAnyFailed ? 'Fail' : 'Pass',
                  valueColor: annualAnyFailed
                      ? const Color(0xFFDC2626)
                      : const Color(0xFF16A34A),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildAnnualStatCard(
      {required String label, required String value, required Color valueColor}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(10),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withOpacity(0.06),
              blurRadius: 4,
              offset: const Offset(0, 1)),
        ],
      ),
      child: Column(
        children: [
          const SizedBox(height: 0),
          Text(label,
              style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF8A8F98),
                  letterSpacing: 0.3)),
          const SizedBox(height: 2),
          Text(value,
              style: TextStyle(
                  fontSize: 20, fontWeight: FontWeight.w800, color: valueColor)),
        ],
      ),
    );
  }

  Widget _buildSummaryTab(int pageIdx) {
    final s = _isAnnualPageFor(pageIdx) ? null : _summaryByExamType[pageIdx];
    // Annual summary isn't synced as its own row index here (it's the
    // isAnnual=1 row, fetched separately) - for this first pass, just show
    // the per-exam-type summary; annual summary can follow once the Score
    // tab's annual path is confirmed against real multi-exam-type data.
    if (s == null) {
      return const Center(child: Text("Annual summary coming soon."));
    }
    // 'raw' carries the unmapped enum value (vgood/good/avg) for the 5
    // rating fields only - null for everything else, which is the signal to
    // render as plain text instead of a colored pill.
    final rows = [
      {'label': 'Attendance', 'value': '${s['attendanceVal'] ?? '-'} out of ${s['attendanceTotal'] ?? '-'}', 'raw': null},
      {'label': 'Highest marks in Class', 'value': s['highestInClass']?.toString() ?? '-', 'raw': null},
      {'label': 'Total Students in Class', 'value': s['totalStudents']?.toString() ?? '-', 'raw': null},
      {'label': 'General Behavior / Conduct', 'value': _displayRating(s['behavior']?.toString()), 'raw': s['behavior']?.toString()},
      {'label': 'Punctuality', 'value': _displayRating(s['punctuality']?.toString()), 'raw': s['punctuality']?.toString()},
      {'label': 'Academic Potential', 'value': _displayRating(s['academicPotential']?.toString()), 'raw': s['academicPotential']?.toString()},
      {'label': 'Effective Class Participation', 'value': _displayRating(s['participation']?.toString()), 'raw': s['participation']?.toString()},
      {'label': 'Creativity', 'value': _displayRating(s['creativity']?.toString()), 'raw': s['creativity']?.toString()},
      {'label': 'Date', 'value': s['examDate']?.toString() ?? '-', 'raw': null},
    ];
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Container(
          decoration: BoxDecoration(
              color: Colors.white, borderRadius: BorderRadius.circular(12)),
          child: Column(
            children: rows.map((r) {
              final raw = r['raw'];
              final isRating = raw != null;
              final colors = isRating ? _ratingColors(raw) : null;
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                decoration: const BoxDecoration(
                    border: Border(bottom: BorderSide(color: Color(0xFFF1F2F4)))),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Text(r['label'] as String,
                          style: const TextStyle(
                              color: Color(0xFF4B5563), fontSize: 14)),
                    ),
                    if (isRating)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        decoration: BoxDecoration(
                            color: colors![0], borderRadius: BorderRadius.circular(6)),
                        child: Text(r['value'] as String,
                            style: TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 14, color: colors[1])),
                      )
                    else
                      Text(r['value'] as String,
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5)),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      ],
    );
  }

  Widget _buildRemarksTab(int pageIdx) {
    final s = _isAnnualPageFor(pageIdx) ? null : _summaryByExamType[pageIdx];
    final remarks = s?['remarks']?.toString();
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
            color: Colors.white, borderRadius: BorderRadius.circular(12)),
        child: Text(
          (remarks == null || remarks.isEmpty) ? "No remarks entered yet." : remarks,
          style: const TextStyle(fontSize: 15.5, height: 1.6, color: Color(0xFF374151)),
        ),
      ),
    );
  }

  // Progress graph (Annual page only) - one line per subject plus an
  // always-on "Overall" combined-percentage line, with a chip selector to
  // isolate a single line. Matches the mockup's ReportCard6Plus.dc.html
  // graph tab, translated from inline SVG to a CustomPainter since Flutter
  // has no raw-SVG-markup equivalent.
  // Only ever called for the Annual page (see _buildTabContent), which
  // already covers every entered exam type regardless of pageIdx - no
  // per-page scoping needed here.
  Widget _buildGraphTab(int pageIdx) {
    // Build subjectName -> [pct per exam type, in _summaryByExamType order].
    final subjectNames = <String>[];
    final subjectPctSeries = <String, List<double>>{};
    final overallSeries = <double>[];

    for (var et in _summaryByExamType) {
      final marks = _marksByExamType[et['examTypeId']] ?? [];
      double sumObt = 0, sumMax = 0;
      for (var m in marks) {
        final name = m['subjectName']?.toString() ?? '';
        final max = _safeNum(m['maxMarks']).toDouble();
        final obt = _safeNum(m['obtainedMarks']).toDouble();
        if (!subjectPctSeries.containsKey(name)) {
          subjectNames.add(name);
          subjectPctSeries[name] = [];
        }
        subjectPctSeries[name]!.add(max > 0 ? (obt / max * 100) : 0);
        sumObt += obt;
        sumMax += max;
      }
      overallSeries.add(sumMax > 0 ? (sumObt / sumMax * 100) : 0);
    }

    final subjectColors = <String, Color>{};
    for (var i = 0; i < subjectNames.length; i++) {
      subjectColors[subjectNames[i]] = _graphPalette[i % _graphPalette.length];
    }

    final xLabels = _summaryByExamType
        .map((et) => (_examTypeLabelFor(et['examTypeId'] as int) ?? '')
            .replaceAll(' Quarterly', ' Qtly')
            .replaceAll(' Semester', ' Sem'))
        .toList();

    // Which series are actually plotted, per the selected chip.
    final seriesToPlot = <String, List<double>>{};
    if (_graphScope == 'all') {
      seriesToPlot.addAll(subjectPctSeries);
    } else if (_graphScope == 'overall') {
      seriesToPlot['overall'] = overallSeries;
    } else if (subjectPctSeries.containsKey(_graphScope)) {
      seriesToPlot[_graphScope] = subjectPctSeries[_graphScope]!;
    }

    final scopeLabel = _graphScope == 'all'
        ? 'all subjects'
        : _graphScope == 'overall'
            ? 'the overall percentage'
            : _graphScope;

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
                  _buildGraphChip('All subjects', 'all', navyBlue),
                  _buildGraphChip('Overall', 'overall', navyBlue),
                  ...subjectNames.map(
                      (s) => _buildGraphChip(s, s, subjectColors[s]!)),
                ],
              ),
              const SizedBox(height: 14),
              SizedBox(
                height: 190,
                width: double.infinity,
                child: CustomPaint(
                  painter: _GraphPainter(
                    series: seriesToPlot,
                    seriesColors: {
                      'overall': navyBlue,
                      ...subjectColors,
                    },
                    xLabels: xLabels,
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'Showing $scopeLabel across ${_summaryByExamType.length} exam types entered so far. Tap a chip to isolate one line, or "Overall" for the combined percentage trend.',
                style: const TextStyle(fontSize: 11.5, color: Color(0xFF9CA3AF), height: 1.4),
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

// Draws the progress-graph's gridlines, y-axis labels, one polyline (+ dots)
// per series in `series`, and x-axis labels - a direct translation of the
// mockup's inline SVG into Canvas drawing calls.
class _GraphPainter extends CustomPainter {
  final Map<String, List<double>> series;
  final Map<String, Color> seriesColors;
  final List<String> xLabels;

  _GraphPainter({required this.series, required this.seriesColors, required this.xLabels});

  @override
  void paint(Canvas canvas, Size size) {
    const left = 34.0, top = 10.0, bottom = 160.0;
    final right = size.width - 6;
    final n = xLabels.length;
    double xAt(int i) => n <= 1 ? (left + right) / 2 : left + (i * (right - left)) / (n - 1);
    double yAt(double pct) => bottom - (pct.clamp(0, 100) / 100) * (bottom - top);

    final gridPaint = Paint()
      ..color = const Color(0xFFEEF0F3)
      ..strokeWidth = 1;
    final labelStyle = TextStyle(fontSize: 10, color: Colors.grey.shade500);

    for (var p in [0, 25, 50, 75, 100]) {
      final y = yAt(p.toDouble());
      canvas.drawLine(Offset(left, y), Offset(right, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(text: '$p', style: labelStyle),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(left - 8 - tp.width, y - tp.height / 2));
    }

    final xLabelStyle = TextStyle(fontSize: 9.5, color: Colors.grey.shade600);
    for (var i = 0; i < xLabels.length; i++) {
      final tp = TextPainter(
        text: TextSpan(text: xLabels[i], style: xLabelStyle),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout(maxWidth: 60);
      tp.paint(canvas, Offset(xAt(i) - tp.width / 2, bottom + 6));
    }

    series.forEach((key, vals) {
      final color = seriesColors[key] ?? Colors.grey;
      final isOverall = key == 'overall';
      final linePaint = Paint()
        ..color = color
        ..strokeWidth = isOverall ? 3 : 2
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
        canvas.drawCircle(Offset(xAt(i), yAt(vals[i])), 2.6, dotPaint);
      }
    });
  }

  @override
  bool shouldRepaint(covariant _GraphPainter oldDelegate) {
    return oldDelegate.series != series || oldDelegate.xLabels != xLabels;
  }
}
