import 'package:bla_flutter_app/models/base_model.dart';
import 'package:bla_flutter_app/utils/helpers.dart';

// One row per (reportCardId, examTypeId, fieldId) - matches
// getAPIReportCardNur5()'s already-flat, pre-joined, pre-ordered response
// exactly (no separate local template-definition table). Category/sub-
// category grouping is derived at render time by scanning sortIndex order
// for fieldType='category'/'sub_category' rows, not stored as columns here.
class ReportCardNur5RowModel implements BaseModel {
  String id;
  String? reportCardId;
  String? examTypeId;
  String? examTypeLabel;
  String? fieldId;
  String? fieldLabel;
  String? fieldType;
  String? fieldIndex;
  String? value;
  int isRtl;
  int? sortIndex;
  String? modifiedDate;
  // Header fields (2026-11-28) - denormalized onto every row rather than a
  // separate table/fetch, same as examTypeLabel above. Same field set as
  // report_card_header_6plus / getAPIReportCard6Plus()'s header object.
  String? studentName;
  String? fathersName;
  String? grNo;
  String? rollNo;
  String? branch;
  int? classNumber;
  String? section;
  String? classTeacher;

  ReportCardNur5RowModel({
    required this.id,
    this.reportCardId,
    this.examTypeId,
    this.examTypeLabel,
    this.fieldId,
    this.fieldLabel,
    this.fieldType,
    this.fieldIndex,
    this.value,
    this.isRtl = 0,
    this.sortIndex,
    this.modifiedDate,
    this.studentName,
    this.fathersName,
    this.grNo,
    this.rollNo,
    this.branch,
    this.classNumber,
    this.section,
    this.classTeacher,
  });

  @override
  Map<String, dynamic> toMap() {
    return {
      'reportCardId': reportCardId,
      'examTypeId': examTypeId,
      'examTypeLabel': examTypeLabel,
      'fieldId': fieldId,
      'fieldLabel': fieldLabel,
      'fieldType': fieldType,
      'fieldIndex': fieldIndex,
      'value': value,
      'isRtl': isRtl,
      'sortIndex': sortIndex,
      'studentName': studentName,
      'fathersName': fathersName,
      'grNo': grNo,
      'rollNo': rollNo,
      'branch': branch,
      'classNumber': classNumber,
      'section': section,
      'classTeacher': classTeacher,
    };
  }

  @override
  Map<String, dynamic> toSQLLiteMap() {
    return toMap();
  }

  factory ReportCardNur5RowModel.fromMap(Map<String, dynamic> map) {
    final fieldLabel = map['fieldLabel']?.toString();
    final fieldValue = map['fieldValue']?.toString();
    return ReportCardNur5RowModel(
      id: map['id'].toString(),
      reportCardId: map['reportCardId']?.toString(),
      examTypeId: map['examTypeId']?.toString(),
      examTypeLabel: map['examTypeName'],
      fieldId: map['fieldId']?.toString(),
      fieldLabel: fieldLabel,
      fieldType: map['fieldType'],
      fieldIndex: map['fieldIndex']?.toString(),
      value: fieldValue,
      isRtl: (containsRtlScript(fieldLabel) || containsRtlScript(fieldValue))
          ? 1
          : 0,
      sortIndex: int.tryParse(map['sortIndex'].toString()),
      modifiedDate: map['modifiedDate'],
      studentName: map['studentName'],
      fathersName: map['fathersName'],
      grNo: map['grNo']?.toString(),
      rollNo: map['rollNo']?.toString(),
      branch: map['branch'],
      classNumber: map['classNumber'] != null
          ? int.tryParse(map['classNumber'].toString())
          : null,
      section: map['section'],
      classTeacher: map['classTeacher'],
    );
  }

  @override
  factory ReportCardNur5RowModel.fromSQLLiteMap(Map<String, dynamic> map) {
    return ReportCardNur5RowModel(
      id: '${map['reportCardId']}-${map['examTypeId']}-${map['fieldId']}',
      reportCardId: map['reportCardId']?.toString(),
      examTypeId: map['examTypeId']?.toString(),
      examTypeLabel: map['examTypeLabel'],
      fieldId: map['fieldId']?.toString(),
      fieldLabel: map['fieldLabel'],
      fieldType: map['fieldType'],
      fieldIndex: map['fieldIndex']?.toString(),
      value: map['value'],
      isRtl: map['isRtl'] != null ? int.parse(map['isRtl'].toString()) : 0,
      sortIndex: map['sortIndex'] != null
          ? int.tryParse(map['sortIndex'].toString())
          : null,
      studentName: map['studentName'],
      fathersName: map['fathersName'],
      grNo: map['grNo']?.toString(),
      rollNo: map['rollNo']?.toString(),
      branch: map['branch'],
      classNumber: map['classNumber'] != null
          ? int.tryParse(map['classNumber'].toString())
          : null,
      section: map['section'],
      classTeacher: map['classTeacher'],
    );
  }

  @override
  String get modelId => id;

  @override
  DateTime get modDate => DateTime.tryParse(modifiedDate ?? '') ?? DateTime.now();

  @override
  String toString() =>
      'ReportCardNur5RowModel(reportCardId: $reportCardId, fieldId: $fieldId, examTypeId: $examTypeId)';
}
