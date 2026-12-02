import 'package:bla_flutter_app/controllers/dashboard_controller.dart';
import 'package:bla_flutter_app/controllers/login_controller.dart';
import 'package:bla_flutter_app/models/student_model.dart';
// import 'package:bla_flutter_app/themes/constants.dart'; // No longer strictly needed if colors are localized
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

// ✅ NEW COLOR THEME
const Color navyBlue = Color(0xFF041434);
const Color goldAccent = Color(0xFFFFC107);

class AppHeader extends StatelessWidget implements PreferredSizeWidget {
  final String title;
  final bool showBackButton;
  // Was only ever used to drive the bell icon's badge count, which was
  // itself a no-op (onPressed was always empty) - removed 2026-10-13.
  // Left as a parameter (now unused) rather than touching every call site
  // that still passes dashboardCtrl.totalUnread, in case a real
  // notification center surfaces it again later.
  final int notificationCount;
  // ✅ Hide the student switcher on screens bound to one specific item
  // (Diary/Correspondence details) - switching the globally selected
  // student there updated the header's own selection highlight but left
  // the item being displayed unchanged, a confusing half-synced state.
  final bool showStudentSwitcher;
  // ✅ Opt-in search support, used by the Diary and Correspondence list
  // screens in place of the bell icon (which has never done anything -
  // onPressed was always a no-op). Left false/null everywhere else so
  // every other screen using this header is unaffected.
  final bool showSearch;
  final bool isSearching;
  final TextEditingController? searchController;
  final ValueChanged<String>? onSearchChanged;
  final VoidCallback? onSearchToggle;
  // ✅ Opt-in Today/Unread filter menu, used alongside search on the Diary
  // and Correspondence list screens. A funnel icon opens a checkable popup
  // menu rather than a permanent row of chips above the list, which read as
  // clutter sitting right on top of the content.
  final bool showFilter;
  final bool todayOnly;
  final bool unreadOnly;
  final ValueChanged<bool>? onTodayChanged;
  final ValueChanged<bool>? onUnreadChanged;

  const AppHeader({
    super.key,
    required this.title,
    this.showBackButton = false,
    this.notificationCount = 0,
    Color backgroundColor = navyBlue, // ✅ Default to Navy Blue
    this.showSearch = false,
    this.isSearching = false,
    this.searchController,
    this.onSearchChanged,
    this.onSearchToggle,
    this.showStudentSwitcher = true,
    this.showFilter = false,
    this.todayOnly = false,
    this.unreadOnly = false,
    this.onTodayChanged,
    this.onUnreadChanged,
  });

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    // 1. Listen to Controllers
    final loginCtrl = Provider.of<LoginController>(context);
    final dashboardCtrl = Provider.of<DashboardController>(context);

    // Get current user and active student ID
    final user = loginCtrl.getUser;
    final selectedStudentId = dashboardCtrl.selectedStudentId;

    // Default Name if null
    final displayName = user != null
        ? "${user.firstname ?? ''} ${user.lastname ?? ''}".trim()
        : "Guest";

    return Container(
      decoration: const BoxDecoration(
        boxShadow: [
          BoxShadow(
            color: Colors.black26,
            blurRadius: 4.0,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: AppBar(
        backgroundColor: navyBlue, // ✅ Updated to Navy Blue
        leading: showBackButton
            ? IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.pop(context),
              )
            : IconButton(
                icon: const Icon(Icons.home, color: Colors.white),
                onPressed: () => Navigator.pushNamed(context, '/dashboard'),
              ),
        title: (showSearch && isSearching)
            ? TextField(
                controller: searchController,
                autofocus: true,
                style: const TextStyle(color: Colors.white),
                cursorColor: Colors.white,
                decoration: const InputDecoration(
                  hintText: "Search...",
                  hintStyle: TextStyle(color: Colors.white70),
                  border: InputBorder.none,
                ),
                onChanged: onSearchChanged,
              )
            : Text(title, style: const TextStyle(color: Colors.white)),
        actions: [
          if (showSearch)
            IconButton(
              icon: Icon(isSearching ? Icons.close : Icons.search,
                  color: Colors.white),
              onPressed: onSearchToggle,
            ),

          if (showFilter) _buildFilterMenu(context),

          // 2. DYNAMIC DROPDOWN
          if (showStudentSwitcher)
            _buildStudentDropdown(context, displayName,
                user?.studentList ?? [], selectedStudentId, dashboardCtrl),

          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Image.asset('assets/images/logo.png', width: 38),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterMenu(BuildContext context) {
    final bool anyActive = todayOnly || unreadOnly;
    return PopupMenuButton<String>(
      icon: Badge(
        isLabelVisible: anyActive,
        smallSize: 8,
        backgroundColor: goldAccent,
        child: const Icon(Icons.filter_list, color: Colors.white),
      ),
      offset: const Offset(0, 50),
      // Each selection toggles that one filter and closes the menu - tap the
      // funnel icon again to toggle the other one. Keeps the menu itself
      // simple rather than building a custom stay-open overlay for just two
      // checkboxes.
      onSelected: (value) {
        // ✅ FIX: closing this popup was handing focus back to the search
        // TextField underneath (since it was the last-focused widget before
        // the popup took over), popping the keyboard back up and covering
        // the now-filtered list. Selecting a filter should dismiss it, not
        // reopen it.
        FocusManager.instance.primaryFocus?.unfocus();
        if (value == 'today') {
          onTodayChanged?.call(!todayOnly);
        } else if (value == 'unread') {
          onUnreadChanged?.call(!unreadOnly);
        }
      },
      itemBuilder: (context) => [
        _buildMenuItem(
            id: 'today',
            text: 'Today',
            icon: Icons.today,
            isSelected: todayOnly),
        _buildMenuItem(
            id: 'unread',
            text: 'Unread',
            icon: Icons.mark_email_unread,
            isSelected: unreadOnly),
      ],
    );
  }

  Widget _buildStudentDropdown(BuildContext context, String userName,
      List<StudentModel> students, String? selectedId,
      DashboardController dashboardCtrl) {
    final totalUnread = dashboardCtrl.totalUnreadAllStudents;
    return PopupMenuButton<String>(
      icon: Badge(
        isLabelVisible: totalUnread > 0,
        label: Text(totalUnread > 99 ? '99+' : totalUnread.toString()),
        backgroundColor: Colors.red,
        child: const Icon(Icons.person, color: Colors.white, size: 28),
      ),
      offset: const Offset(0, 50),
      onSelected: (value) => _handleSelection(value, context),
      itemBuilder: (context) {
        List<PopupMenuEntry<String>> items = [];

        // Header (User Name)
        items.add(_buildMenuHeader(userName));
        items.add(const PopupMenuDivider());

        // "Show All" Option
        items.add(_buildMenuItem(
            id: "all",
            text: "Show All",
            icon: Icons.all_inclusive,
            isSelected: selectedId == null));

        // Dynamic Student List - each gets its own unread badge, so a
        // parent can tell at a glance which kid has something new without
        // switching to them first.
        for (var student in students) {
          items.add(_buildMenuItem(
              id: student.id,
              text: student.studentName,
              icon: Icons.school,
              isSelected: selectedId == student.id,
              unreadCount: dashboardCtrl.unreadByStudent[student.id] ?? 0));
        }

        // Footer (Logout)
        items.add(const PopupMenuDivider());
        items.add(_buildMenuItem(
            id: "logout",
            text: "Log Out",
            icon: Icons.logout,
            isDestructive: true));

        return items;
      },
    );
  }

  PopupMenuItem<String> _buildMenuHeader(String title) {
    return PopupMenuItem<String>(
      enabled: false,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title.toUpperCase(),
            style: const TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 16,
                color: Colors.black87),
          ),
          const Text(
            'Select a student to filter data.',
            style: TextStyle(fontSize: 12, color: Colors.grey),
          ),
        ],
      ),
    );
  }

  PopupMenuItem<String> _buildMenuItem({
    required String id,
    required String text,
    required IconData icon,
    bool isSelected = false,
    bool isDestructive = false,
    int unreadCount = 0,
  }) {
    return PopupMenuItem<String>(
      value: id,
      child: Container(
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFFE3F2FD) : null,
          borderRadius: BorderRadius.circular(4),
        ),
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
        child: Row(
          children: [
            // Badge sits at the icon's top-left corner, like the dashboard
            // cards' own unread badges, rather than trailing after the
            // label where it read as misaligned.
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(icon,
                    size: 20, color: isDestructive ? Colors.red : Colors.grey[700]),
                if (unreadCount > 0)
                  Positioned(
                    top: -6,
                    left: -6,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                          color: Colors.red, borderRadius: BorderRadius.circular(8)),
                      child: Text(
                        unreadCount > 99 ? '99+' : unreadCount.toString(),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  color: isDestructive ? Colors.red : Colors.black87,
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
            if (isSelected)
              const Padding(
                padding: EdgeInsets.only(left: 6),
                child: Icon(Icons.check_circle, size: 18, color: Colors.blue),
              ),
          ],
        ),
      ),
    );
  }

  void _handleSelection(String value, BuildContext context) {
    if (value == 'logout') {
      _confirmLogout(context);
    } else {
      final dashboardCtrl =
          Provider.of<DashboardController>(context, listen: false);

      if (value == "all") {
        dashboardCtrl.selectStudent(null);
      } else {
        dashboardCtrl.selectStudent(value);
      }
    }
  }

  void _confirmLogout(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Log Out"),
        content: const Text(
            "Are you sure you want to log out?\n\nYou'll need to enter your password again next time. Your downloaded data (diary, correspondence, report cards) stays on this device - use \"Reset App Data\" in Settings if you want that cleared too."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("Cancel"),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              Provider.of<LoginController>(context, listen: false)
                  .logoutOrExit();
              Navigator.pushNamedAndRemoveUntil(
                  context, '/login', (route) => false);
            },
            child: const Text("Log Out", style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
  }
}
