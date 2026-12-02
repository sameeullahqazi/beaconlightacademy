import 'dart:convert';
import 'package:bla_flutter_app/data/sources/remote/api_data_source_interface.dart';
import 'package:bla_flutter_app/constants/api_strings.dart';
import 'package:bla_flutter_app/models/base_model.dart';
import 'package:bla_flutter_app/models/report_card_nur5_row_model.dart';
import 'package:http/http.dart' as http;

class ApiReportCardNur5DataSource implements APIDataSourceInterface {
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
        '${baseUrl}?endpoint=apiReportCardNur5&accessToken=$accessToken&userId=$userId';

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
          dataList.map((c) => ReportCardNur5RowModel.fromMap(c)).toList();
      var date = response.headers["date"];
      return {"date": date, "dataList": convertedDataList};
    } else {
      throw Exception(
          'Failed to fetch ${runtimeType.toString()}. Response code: ${response.statusCode} body:${response.body} request: ${response.request.toString()}');
    }
  }
}
