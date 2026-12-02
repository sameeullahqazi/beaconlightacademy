import 'package:bla_flutter_app/components/app_footer.dart';
import 'package:bla_flutter_app/components/app_header.dart';
import 'package:bla_flutter_app/controllers/dashboard_controller.dart';
import 'package:bla_flutter_app/controllers/login_controller.dart';
import 'package:bla_flutter_app/models/data_fetches_model.dart';
import 'package:bla_flutter_app/models/report_card_list_model.dart';
import 'package:bla_flutter_app/screens/report_card_6plus_details.dart';
import 'package:bla_flutter_app/screens/report_card_nur5_details.dart';
import 'package:bla_flutter_app/services/data_sync_service.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'dart:async';

const Color navyBlue = Color(0xFF041434);
const Color goldAccent = Color(0xFFFFC107);

class ReportCardsListScreen extends StatefulWidget {
  const ReportCardsListScreen({super.key});

  @override
  State<ReportCardsListScreen> createState() => _ReportCardsListScreenState();
}

class _ReportCardsListScreenState extends State<ReportCardsListScreen> {
  List<ReportCardListModel> _items = [];
  bool _isLoading = true;

  bool _isSearching = false;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  bool _unreadOnly = false;
  StreamSubscription? _syncSubscription;

  @override
  void initState() {
    super.initState();
    _loadData();

    // Without this, a sync triggered elsewhere (footer Refresh button, auto
    // background sync) updates SQLite correctly but this already-mounted
    // screen never re-reads it - the Available/Unread badges only ever
    // updated on initState() or an actual pull-to-refresh gesture, so a
    // background sync's changes stayed invisible until the screen was torn
    // down and rebuilt by navigating away and back. Same pattern Diary/
    // Correspondence's list screens already use.
    _syncSubscription = DataSyncService.instance.stateStream.listen((state) {
      if (state == SyncState.synced) {
        if (mounted) _loadData();
      }
    });
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchDebounce?.cancel();
    _syncSubscription?.cancel();
    super.dispose();
  }

  void _toggleSearch() {
    setState(() {
      if (_isSearching) {
        _isSearching = false;
        _searchQuery = '';
        _searchController.clear();
        _unreadOnly = false;
      } else {
        _isSearching = true;
      }
    });
  }

  void _onSearchChanged(String val) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) setState(() => _searchQuery = val);
    });
  }

  List<ReportCardListModel> get _filteredItems {
    return _items.where((item) {
      if (_searchQuery.trim().isNotEmpty) {
        final q = _searchQuery.trim().toLowerCase();
        if (!(item.studentName?.toLowerCase().contains(q) ?? false)) {
          return false;
        }
      }
      if (_unreadOnly && !(item.state == 'available' && item.bRead == 0)) {
        return false;
      }
      return true;
    }).toList();
  }

  Future<void> _loadData() async {
    final repo =
        Provider.of<LoginController>(context, listen: false).getDataRepository();
    if (repo == null) return;
    final items = await repo.getReportCardsList();
    if (mounted) {
      setState(() {
        _items = items;
        _isLoading = false;
      });
    }
  }

  // Pull-to-refresh used to call _loadData() directly, which only re-reads
  // local SQLite - same gap Diary's pull-to-refresh had before its
  // 2026-11-13 fix (see diary.dart's _refreshFromServer()). Scoped to just
  // FetchAction.reportCardsList, matching the per-screen partial-sync design
  // used there.
  Future<void> _refreshFromServer() async {
    final loginCtrl = Provider.of<LoginController>(context, listen: false);
    await loginCtrl
        .manualSync(context, onlyEntities: {FetchAction.reportCardsList});
    await _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final dashboardCtrl = Provider.of<DashboardController>(context);
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppHeader(
        title: "Report Cards",
        showBackButton: true,
        backgroundColor: navyBlue,
        notificationCount: dashboardCtrl.totalUnread,
        // Unlike the detail screens (Score/Summary/Remarks), switching the
        // selected student here doesn't conflict with anything being
        // displayed - this list already always shows every child at once -
        // so the switcher (and search/filter, matching Diary/Correspondence)
        // stays visible here, only hidden on the detail screens.
        showSearch: true,
        isSearching: _isSearching,
        searchController: _searchController,
        onSearchToggle: _toggleSearch,
        onSearchChanged: _onSearchChanged,
        showFilter: _isSearching,
        unreadOnly: _unreadOnly,
        onUnreadChanged: (val) => setState(() => _unreadOnly = val),
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : _filteredItems.isEmpty
              ? Center(
                  child: Text(_items.isEmpty
                      ? "No children found."
                      : "No matching report cards."))
              : RefreshIndicator(
                  onRefresh: _refreshFromServer,
                  child: ListView.separated(
                    padding: const EdgeInsets.all(14),
                    itemCount: _filteredItems.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 12),
                    itemBuilder: (ctx, i) => _buildRow(_filteredItems[i]),
                  ),
                ),
      bottomNavigationBar: const AppFooter(),
    );
  }

  Widget _buildRow(ReportCardListModel item) {
    final isTappable = item.state == 'available';
    final isUnread = isTappable && item.bRead == 0;
    final initial = (item.studentName?.trim().isNotEmpty ?? false)
        ? item.studentName!.trim()[0].toUpperCase()
        : '?';

    Color accentColor = Colors.transparent;
    Widget trailing;
    switch (item.state) {
      case 'available':
        trailing = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: const BoxDecoration(
                  color: Color(0xFF16A34A), shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            const Text("Available",
                style: TextStyle(
                    color: Color(0xFF16A34A),
                    fontSize: 11,
                    fontWeight: FontWeight.bold)),
            const SizedBox(width: 6),
            const Icon(Icons.chevron_right, color: Colors.grey, size: 18),
          ],
        );
        break;
      case 'fee_defaulter':
        accentColor = const Color(0xFFDC2626);
        trailing = const Icon(Icons.error_outline,
            color: Color(0xFFDC2626), size: 18);
        break;
      default:
        trailing = const SizedBox.shrink();
    }

    return InkWell(
      onTap: isTappable ? () => _openDetail(item) : null,
      child: Container(
        decoration: BoxDecoration(
          // Same unread treatment as Diary/Correspondence list rows.
          color: isUnread ? Colors.blue.shade50 : Colors.white,
          borderRadius: BorderRadius.circular(12),
          border: accentColor != Colors.transparent
              ? Border(left: BorderSide(color: accentColor, width: 3))
              : null,
          boxShadow: const [
            BoxShadow(
                color: Color(0x14000000), blurRadius: 6, offset: Offset(0, 2))
          ],
        ),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          children: [
            // Same top-left circular badge pattern as Diary/Correspondence's
            // list rows (see correspondence.dart) - report cards don't have
            // a real "count" the way correspondence messages do (it's
            // always exactly one report card per row), so this is just a
            // fixed "1" whenever the row is unread, for the same at-a-
            // glance visual signal.
            Stack(
              clipBehavior: Clip.none,
              children: [
                CircleAvatar(
                  radius: 21,
                  backgroundColor: isTappable ? navyBlue : const Color(0xFFE5E7EB),
                  child: Text(
                    initial,
                    style: TextStyle(
                        color: isTappable ? goldAccent : const Color(0xFF9CA3AF),
                        fontWeight: FontWeight.bold),
                  ),
                ),
                if (isUnread)
                  Positioned(
                    top: -6,
                    left: -6,
                    child: Container(
                      padding: const EdgeInsets.all(4),
                      constraints: const BoxConstraints(minWidth: 22, minHeight: 22),
                      decoration: const BoxDecoration(
                          color: Color(0xFFF44336), shape: BoxShape.circle),
                      alignment: Alignment.center,
                      child: const Text('1',
                          style: TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold)),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item.studentName ?? 'Unknown',
                      style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: isTappable
                              ? const Color(0xFF111827)
                              : const Color(0xFF374151))),
                  const SizedBox(height: 2),
                  Text(
                    item.state == 'available'
                        ? 'Class ${item.classNumber ?? ''}'
                        : (item.stateMessage ?? ''),
                    style: TextStyle(
                        fontSize: 11.5,
                        color: item.state == 'fee_defaulter'
                            ? const Color(0xFFDC2626)
                            : const Color(0xFF8A8F98)),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
            trailing,
          ],
        ),
      ),
    );
  }

  void _openDetail(ReportCardListModel item) {
    final reportCardId = int.tryParse(item.reportCardId ?? '');
    if (reportCardId == null) return;

    final loginCtrl = Provider.of<LoginController>(context, listen: false);
    final repo = loginCtrl.getDataRepository();
    if (item.bRead == 0) {
      // Instant local update + real server round-trip (markReportCardRead),
      // same two-step pattern as Diary/Correspondence's own mark-as-read.
      repo
          ?.markReportCardAsRead(item.studentId, reportCardId.toString(),
              authService: loginCtrl.authService)
          .catchError((e) {
        print("Report card mark-as-read failed: $e");
      });
    }

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => item.classBand == 'nur5'
            ? ReportCardNur5DetailsScreen(
                reportCardId: reportCardId,
                studentName: item.studentName ?? '',
                classNumber: int.tryParse(item.classNumber ?? ''))
            : ReportCard6PlusDetailsScreen(
                reportCardId: reportCardId, studentName: item.studentName ?? ''),
      ),
    ).then((_) {
      // Silently refresh so the unread highlight disappears instantly, and
      // nudge the dashboard badge count down - same pattern as
      // Correspondence's list screen.
      _loadData();
      if (mounted) {
        Provider.of<DashboardController>(context, listen: false).refreshCounts();
      }
    });
  }
}
