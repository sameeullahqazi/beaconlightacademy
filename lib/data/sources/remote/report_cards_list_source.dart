import 'dart:convert';
import 'package:bla_flutter_app/data/sources/remote/api_data_source_interface.dart';
import 'package:bla_flutter_app/constants/api_strings.dart';
import 'package:bla_flutter_app/models/base_model.dart';
import 'package:bla_flutter_app/models/report_card_list_model.dart';
import 'package:http/http.dart' as http;

class ApiReportCardsListDataSource implements APIDataSourceInterface {
  final String baseUrl = APIStrings.baseUrl;

  @override
  Future<Map<String, dynamic>> fetchData({
    String cookies = "",
    List<String>? params,
    bool shouldDownloadJson = false,
    String? userId,
    String? accessToken,
  }) async {
    var url =
        '${baseUrl}?endpoint=apiReportCardList&accessToken=$accessToken&userId=$userId';

    // getAPIReportCardList() deliberately has no modifiedDate/offset/limit
    // support server-side (re-resolves the full gating state every call,
    // bounded by one parent's own children) - any params syncEntity() adds
    // are harmlessly ignored, same effect as not sending them.
    if (params != null && params.isNotEmpty) {
      url += "&${params.join('&')}";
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
      var dataList = jsonDecode(response.body)['data'] as List<dynamic>;
      List<BaseModel> convertedDataList =
          dataList.map((c) => ReportCardListModel.fromMap(c)).toList();
      var date = response.headers["date"];
      return {"date": date, "dataList": convertedDataList};
    } else {
      throw Exception(
          'Failed to fetch ${runtimeType.toString()}. Response code: ${response.statusCode} body:${response.body} request: ${response.request.toString()}');
    }
  }
}
