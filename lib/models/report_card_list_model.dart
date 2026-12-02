import 'package:bla_flutter_app/models/base_model.dart';

class ReportCardListModel implements BaseModel {
  String studentId;
  String? studentName;
  String? classId;
  String? classNumber;
  String? classBand;
  String? reportCardId;
  String? modifiedDate;
  String? state;
  String? stateMessage;
  int bRead;
  int isDeleted;

  ReportCardListModel({
    required this.studentId,
    this.studentName,
    this.classId,
    this.classNumber,
    this.classBand,
    this.reportCardId,
    this.modifiedDate,
    this.state,
    this.stateMessage,
    this.bRead = 0,
    this.isDeleted = 0,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'studentId': studentId,
      'studentName': studentName,
      'classId': classId,
      'classNumber': classNumber,
      'classBand': classBand,
      'reportCardId': reportCardId,
      'modifiedDate': modifiedDate,
      'state': state,
      'stateMessage': stateMessage,
      'bRead': bRead,
      'is_deleted': isDeleted,
    };
  }

  @override
  Map<String, dynamic> toSQLLiteMap() {
    return toMap();
  }

  // API field is 'message', local column is 'stateMessage' - kept distinct
  // from the generic word "message" so it's unambiguous this is specifically
  // the hidden-reason/dues-notice text for the resolved `state`, not a
  // catch-all message field.
  factory ReportCardListModel.fromMap(Map<String, dynamic> map) {
    return ReportCardListModel(
      studentId: map['studentId'].toString(),
      studentName: map['studentName'],
      classId: map['classId']?.toString(),
      classNumber: map['classNumber']?.toString(),
      classBand: map['classBand'],
      reportCardId: map['reportCardId']?.toString(),
      modifiedDate: map['modifiedDate'],
      state: map['state'],
      stateMessage: map['message'],
      bRead: map['bRead'] != null ? int.tryParse(map['bRead'].toString()) ?? 0 : 0,
      isDeleted: 0,
    );
  }

  @override
  factory ReportCardListModel.fromSQLLiteMap(Map<String, dynamic> map) {
    return ReportCardListModel(
      studentId: map['studentId'].toString(),
      studentName: map['studentName'],
      classId: map['classId']?.toString(),
      classNumber: map['classNumber']?.toString(),
      classBand: map['classBand'],
      reportCardId: map['reportCardId']?.toString(),
      modifiedDate: map['modifiedDate'],
      state: map['state'],
      stateMessage: map['stateMessage'],
      bRead: map['bRead'] != null ? int.parse(map['bRead'].toString()) : 0,
      isDeleted: map['is_deleted'] != null
          ? int.parse(map['is_deleted'].toString())
          : 0,
    );
  }

  @override
  String get modelId => studentId;

  @override
  DateTime get modDate => DateTime.tryParse(modifiedDate ?? '') ?? DateTime.now();

  @override
  String toString() => 'ReportCardListModel(studentId: $studentId, state: $state)';
}
