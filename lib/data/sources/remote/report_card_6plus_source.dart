import 'dart:convert';
import 'package:bla_flutter_app/constants/api_strings.dart';
import 'package:http/http.dart' as http;

// Deliberately does NOT implement APIDataSourceInterface - that interface's
// contract (fetchData() -> {"dataList": List<BaseModel>}) assumes one API
// response row maps to one local table row, which doesn't hold here:
// getAPIReportCard6Plus() returns one composite object per report card
// (examTypes/subjects/marks/summary bundled together), which syncReport
// Card6PlusDetails() in DataRepository flattens into two different local
// tables (report_card_marks_6plus, report_card_summary_6plus).
class ApiReportCard6PlusDataSource {
  final String baseUrl = APIStrings.baseUrl;

  Future<List<dynamic>> fetchReportCards({
    String cookies = "",
    String? modifiedDate,
    int? reportCardId,
    String? userId,
    String? accessToken,
  }) async {
    var url =
        '${baseUrl}?endpoint=apiReportCard6Plus&accessToken=$accessToken&userId=$userId';
    if (reportCardId != null) {
      // On-demand single-card fetch - the server ignores modifiedDate
      // entirely once this is set (see getAPIReportCard6Plus()).
      url += "&reportCardId=$reportCardId";
    } else if (modifiedDate != null && modifiedDate.isNotEmpty) {
      url += "&modifiedDate=$modifiedDate";
    }

    var uri = Uri.parse(url);
    final response = await http.get(
      uri,
      headers: <String, String>{
        'Content-Type': 'application/json',
        "Connection": "keep-alive",
        'Cookie': cookies,
      },
    );
    if (response.statusCode == 200) {
      return jsonDecode(response.body)['data'] as List<dynamic>;
    } else {
      throw Exception(
          'Failed to fetch ${runtimeType.toString()}. Response code: ${response.statusCode} body:${response.body} request: ${response.request.toString()}');
    }
  }
}
