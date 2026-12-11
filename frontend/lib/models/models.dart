import '../core/formatters.dart' as fmt;

/// İçerideki aktif araç.
class ActiveSession {
  final int id;
  final String plate;
  final DateTime? entryTime;
  final int elapsedMinutes;
  final double estimatedFee;
  final bool isSubscriber;
  final String? entryImage;
  final String? entryRearImage;
  final String? entryLeftImage;
  final String? entryRightImage;
  final double? confidence;
  final String? keySlot;
  final bool isForeignPlate;
  final String countryCode;
  final int? subscriberId;
  final int serviceCount;
  final double serviceDue;
  final bool hasUnfinishedService;
  final bool dualVerified;
  final bool isPrepaid;
  final DateTime? paidAt;
  final double prepaidAmount;
  final String? prepaidMethod;
  final DateTime? exitDeadline;
  final int remainingExitMinutes;
  final bool prepaidExpired;
  final double remainingDue;
  final int dayMinutes;
  final int nightMinutes;
  final double dayFee;
  final double nightFee;
  final String breakdownText;
  final int? visitGroupId;
  final String? visitUnitLabel;
  final bool hasGuestPass;
  final String? guestPassHost;
  final String? guestPassType;
  final int guestDiscountMinutes;

  ActiveSession({
    required this.id,
    required this.plate,
    required this.entryTime,
    required this.elapsedMinutes,
    required this.estimatedFee,
    required this.isSubscriber,
    this.entryImage,
    this.entryRearImage,
    this.entryLeftImage,
    this.entryRightImage,
    this.confidence,
    this.keySlot,
    this.isForeignPlate = false,
    this.countryCode = 'TR',
    this.subscriberId,
    this.serviceCount = 0,
    this.serviceDue = 0,
    this.hasUnfinishedService = false,
    this.dualVerified = false,
    this.isPrepaid = false,
    this.paidAt,
    this.prepaidAmount = 0,
    this.prepaidMethod,
    this.exitDeadline,
    this.remainingExitMinutes = 0,
    this.prepaidExpired = false,
    this.remainingDue = 0,
    this.dayMinutes = 0,
    this.nightMinutes = 0,
    this.dayFee = 0,
    this.nightFee = 0,
    this.breakdownText = '',
    this.visitGroupId,
    this.visitUnitLabel,
    this.hasGuestPass = false,
    this.guestPassHost,
    this.guestPassType,
    this.guestDiscountMinutes = 0,
  });

  factory ActiveSession.fromJson(Map<String, dynamic> j) => ActiveSession(
        id: fmt.toInt(j['id']),
        plate: '${j['plate_number']}',
        entryTime: fmt.parseDt(j['entry_time']),
        elapsedMinutes: fmt.toInt(j['elapsed_minutes']),
        estimatedFee: fmt.toDouble(j['estimated_fee']),
        isSubscriber: j['is_subscriber'] == true,
        entryImage: j['entry_image_path'] as String?,
        entryRearImage: j['entry_rear_image_path'] as String?,
        entryLeftImage: j['entry_left_image_path'] as String?,
        entryRightImage: j['entry_right_image_path'] as String?,
        confidence: j['confidence'] == null ? null : fmt.toDouble(j['confidence']),
        keySlot: j['key_slot'] as String?,
        isForeignPlate: j['is_foreign_plate'] == true,
        countryCode: ((j['country_code'] ?? '').toString().trim().isNotEmpty
                ? '${j['country_code']}'
                : (j['is_foreign_plate'] == true ? 'INT' : 'TR'))
            .toUpperCase(),
        subscriberId: j['subscriber_id'] == null ? null : fmt.toInt(j['subscriber_id']),
        serviceCount: fmt.toInt(j['service_count']),
        serviceDue: fmt.toDouble(j['service_due']),
        hasUnfinishedService: j['has_unfinished_service'] == true,
        dualVerified: j['dual_verified'] == true,
        isPrepaid: j['is_prepaid'] == true,
        paidAt: fmt.parseDt(j['paid_at']),
        prepaidAmount: fmt.toDouble(j['prepaid_amount']),
        prepaidMethod: j['prepaid_method'] as String?,
        exitDeadline: fmt.parseDt(j['exit_deadline']),
        remainingExitMinutes: fmt.toInt(j['remaining_exit_minutes']),
        prepaidExpired: j['prepaid_expired'] == true,
        remainingDue: j.containsKey('remaining_due')
            ? fmt.toDouble(j['remaining_due'])
            : fmt.toDouble(j['estimated_fee']),
        dayMinutes: fmt.toInt(j['day_minutes']),
        nightMinutes: fmt.toInt(j['night_minutes']),
        dayFee: fmt.toDouble(j['day_fee']),
        nightFee: fmt.toDouble(j['night_fee']),
        breakdownText: (j['breakdown_text'] ?? '').toString(),
        visitGroupId: j['visit_group_id'] == null ? null : fmt.toInt(j['visit_group_id']),
        visitUnitLabel: j['visit_unit_label'] as String?,
        hasGuestPass: j['has_guest_pass'] == true,
        guestPassHost: j['guest_pass_host'] as String?,
        guestPassType: j['guest_pass_type'] as String?,
        guestDiscountMinutes: fmt.toInt(j['guest_discount_minutes']),
      );

  /// Liste açıkken yerel saatle güncel geçen süre.
  int get liveMinutes {
    if (entryTime == null) return elapsedMinutes;
    final m = DateTime.now().difference(entryTime!).inMinutes;
    return m < 0 ? 0 : m;
  }
}

/// Çıkış kartı önizlemesi (EXIT_PAYMENT_REQUIRED / preview / fuzzy aday).
class ExitPreview {
  final int sessionId;
  final String plate;
  final DateTime? entryTime;
  final DateTime? exitTime;
  final String? exitTimeRaw;
  final int durationMinutes;
  final String durationText;
  final double parkingFee;
  final double serviceFee;
  final double fee;
  final int dayMinutes;
  final int nightMinutes;
  final double dayFee;
  final double nightFee;
  final String breakdownText;
  final List<Map<String, dynamic>> serviceOrders;
  final List<Map<String, dynamic>> unfinishedServices;
  final bool isSubscriber;
  final String? subscriberName;
  final bool inGrace;
  final String? suggestedMethod;
  final String? entryImage;
  final String? exitImage;
  final String? entryRearImage;
  final String? exitRearImage;
  final String? entryRearPlate;
  final String? exitRearPlate;
  final bool dualVerified;
  final bool isForeignPlate;
  final String countryCode;
  final int? distance;
  final String? rawText;
  final double? confidence;
  final bool isPrepaid;
  final DateTime? paidAt;
  final double alreadyPaid;
  final String? prepaidMethod;
  final DateTime? exitDeadline;
  final int exitGraceMinutes;
  final bool withinPrepayGrace;
  final int remainingExitMinutes;
  final bool prepayOvertime;
  final Map<String, dynamic>? guestPass;

  bool get hasGuestPass => guestPass != null;
  String? get guestPassHost => guestPass?['host_name']?.toString();

  ExitPreview({
    required this.sessionId,
    required this.plate,
    required this.entryTime,
    required this.exitTime,
    required this.exitTimeRaw,
    required this.durationMinutes,
    required this.durationText,
    this.parkingFee = 0,
    this.serviceFee = 0,
    required this.fee,
    this.dayMinutes = 0,
    this.nightMinutes = 0,
    this.dayFee = 0,
    this.nightFee = 0,
    this.breakdownText = '',
    this.serviceOrders = const [],
    this.unfinishedServices = const [],
    required this.isSubscriber,
    this.subscriberName,
    required this.inGrace,
    this.suggestedMethod,
    this.entryImage,
    this.exitImage,
    this.entryRearImage,
    this.exitRearImage,
    this.entryRearPlate,
    this.exitRearPlate,
    this.dualVerified = false,
    this.isForeignPlate = false,
    this.countryCode = 'TR',
    this.distance,
    this.rawText,
    this.confidence,
    this.isPrepaid = false,
    this.paidAt,
    this.alreadyPaid = 0,
    this.prepaidMethod,
    this.exitDeadline,
    this.exitGraceMinutes = 15,
    this.withinPrepayGrace = false,
    this.remainingExitMinutes = 0,
    this.prepayOvertime = false,
    this.guestPass,
  });

  factory ExitPreview.fromJson(Map<String, dynamic> j) {
    final sess = j['session'] is Map ? j['session'] as Map : null;
    final isForeign = j['is_foreign_plate'] == true || sess?['is_foreign_plate'] == true;
    final rawCc = (j['country_code'] ?? sess?['country_code'] ?? '').toString().trim().toUpperCase();
    return ExitPreview(
      sessionId: fmt.toInt(j['session_id']),
      plate: '${j['plate_number']}',
      entryTime: fmt.parseDt(j['entry_time']),
      exitTime: fmt.parseDt(j['exit_time']),
      exitTimeRaw: j['exit_time']?.toString(),
      durationMinutes: fmt.toInt(j['duration_minutes']),
      durationText: (j['duration_text'] ??
              fmt.durationText(fmt.toInt(j['duration_minutes'])))
          .toString(),
      parkingFee: j.containsKey('parking_fee')
          ? fmt.toDouble(j['parking_fee'])
          : fmt.toDouble(j['fee']),
      serviceFee: fmt.toDouble(j['service_fee']),
      fee: fmt.toDouble(j['fee']),
      dayMinutes: fmt.toInt(j['day_minutes']),
      nightMinutes: fmt.toInt(j['night_minutes']),
      dayFee: fmt.toDouble(j['day_fee']),
      nightFee: fmt.toDouble(j['night_fee']),
      breakdownText: (j['breakdown_text'] ?? '').toString(),
      serviceOrders: ((j['service_orders'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
      unfinishedServices: ((j['unfinished_services'] as List?) ?? [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
      isSubscriber: j['is_subscriber'] == true,
      subscriberName: j['subscriber_name'] as String?,
      inGrace: j['in_grace'] == true,
      suggestedMethod: j['suggested_method'] as String?,
      entryImage: j['entry_image_path'] as String?,
      exitImage: j['exit_image_path'] as String?,
      entryRearImage: j['entry_rear_image_path'] as String?,
      exitRearImage: j['exit_rear_image_path'] as String?,
      entryRearPlate: j['entry_rear_plate'] as String?,
      exitRearPlate: j['exit_rear_plate'] as String?,
      dualVerified: j['dual_verified'] == true,
      isForeignPlate: isForeign,
      countryCode: rawCc.isNotEmpty ? rawCc : (isForeign ? 'INT' : 'TR'),
      distance: j['distance'] == null ? null : fmt.toInt(j['distance']),
      rawText: j['raw_text'] as String?,
      confidence: j['confidence'] == null ? null : fmt.toDouble(j['confidence']),
      isPrepaid: j['is_prepaid'] == true,
      paidAt: fmt.parseDt(j['paid_at']),
      alreadyPaid: fmt.toDouble(j['already_paid']),
      prepaidMethod: j['prepaid_method'] as String?,
      exitDeadline: fmt.parseDt(j['exit_deadline']),
      exitGraceMinutes: j.containsKey('exit_grace_minutes')
          ? fmt.toInt(j['exit_grace_minutes'])
          : 15,
      withinPrepayGrace: j['within_prepay_grace'] == true,
      remainingExitMinutes: fmt.toInt(j['remaining_exit_minutes']),
      prepayOvertime: j['prepay_overtime'] == true,
      guestPass: j['guest_pass'] is Map
          ? Map<String, dynamic>.from(j['guest_pass'] as Map)
          : null,
    );
  }

  ExitPreview withExitImage(String? image) => ExitPreview(
        sessionId: sessionId,
        plate: plate,
        entryTime: entryTime,
        exitTime: exitTime,
        exitTimeRaw: exitTimeRaw,
        durationMinutes: durationMinutes,
        durationText: durationText,
        parkingFee: parkingFee,
        serviceFee: serviceFee,
        fee: fee,
        dayMinutes: dayMinutes,
        nightMinutes: nightMinutes,
        dayFee: dayFee,
        nightFee: nightFee,
        breakdownText: breakdownText,
        serviceOrders: serviceOrders,
        unfinishedServices: unfinishedServices,
        isSubscriber: isSubscriber,
        subscriberName: subscriberName,
        inGrace: inGrace,
        suggestedMethod: suggestedMethod,
        entryImage: entryImage,
        exitImage: image ?? exitImage,
        entryRearImage: entryRearImage,
        exitRearImage: exitRearImage,
        entryRearPlate: entryRearPlate,
        exitRearPlate: exitRearPlate,
        dualVerified: dualVerified,
        isForeignPlate: isForeignPlate,
        countryCode: countryCode,
        distance: distance,
        rawText: rawText,
        confidence: confidence,
        isPrepaid: isPrepaid,
        paidAt: paidAt,
        alreadyPaid: alreadyPaid,
        prepaidMethod: prepaidMethod,
        exitDeadline: exitDeadline,
        exitGraceMinutes: exitGraceMinutes,
        withinPrepayGrace: withinPrepayGrace,
        remainingExitMinutes: remainingExitMinutes,
        prepayOvertime: prepayOvertime,
        guestPass: guestPass,
      );
}

/// Kamera kutusunda gösterilen son okuma.
class GateView {
  String? plate;
  String countryCode = 'TR';
  bool isForeign = false;
  String? image;
  DateTime? at;
  double? confidence;
  String? note;
  bool warning = false;
  bool ignored = false;
}

enum NoticeLevel { info, success, warning, error }

class UiNotice {
  final String message;
  final NoticeLevel level;
  UiNotice(this.message, [this.level = NoticeLevel.info]);
}
