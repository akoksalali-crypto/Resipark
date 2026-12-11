import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../core/sound_service.dart';
import '../../core/theme.dart';
import '../../state/parking_provider.dart';
import '../../widgets/expandable_panel_modal.dart';
import '../../widgets/pin_dialog.dart';
import '../../widgets/qr_code_dialog.dart';
import 'camera_wizard_dialog.dart';

class SettingsDialog extends StatefulWidget {
  final VoidCallback onClose;
  final bool isExpanded;
  const SettingsDialog({super.key, required this.onClose, this.isExpanded = false});

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  final _entryRtsp = TextEditingController();
  final _entryRearRtsp = TextEditingController();
  final _exitRtsp = TextEditingController();
  final _exitRearRtsp = TextEditingController();
  final _sideLeftRtsp = TextEditingController();
  final _sideRightRtsp = TextEditingController();
  final _fusionWindow = TextEditingController();
  final _entryPort = TextEditingController();
  final _exitPort = TextEditingController();
  final _modbusHost = TextEditingController();
  final _modbusPort = TextEditingController();
  final _modbusUnitId = TextEditingController();
  final _pulseMs = TextEditingController();
  final _baud = TextEditingController();
  final _onHex = TextEditingController();
  final _offHex = TextEditingController();
  final _grace = TextEditingController();
  final _exitGraceAfterPay = TextEditingController();
  final _cooldown = TextEditingController();
  final _fuzzy = TextEditingController();
  final _capacity = TextEditingController();
  final _smsUser = TextEditingController();
  final _smsPass = TextEditingController();
  final _smsTitle = TextEditingController();
  final _smsGsmPort = TextEditingController();
  final _waApiUrl = TextEditingController();
  final _waPhoneId = TextEditingController();
  final _waToken = TextEditingController();
  final _waTplReady = TextEditingController();
  final _waTplCreate = TextEditingController();
  final _waTplLang = TextEditingController();
  final _waLocationUrl = TextEditingController();
  final _kioskPosEndpoint = TextEditingController();
  final _kioskPosTimeout = TextEditingController();
  final _kioskWebhookSecret = TextEditingController();
  final _portalVposEndpoint = TextEditingController();
  final _portalWebhookSecret = TextEditingController();
  final _portalVposApiKey = TextEditingController();
  final _contractAddress = TextEditingController();
  final _contractPhone = TextEditingController();
  final _contractTerms = TextEditingController();
  final _washSmsTemplate = TextEditingController();
  final _washSmsCreateTemplate = TextEditingController();
  final _receiptHeader = TextEditingController();
  final _receiptFooter = TextEditingController();
  final _receiptPrinterIp = TextEditingController();
  final _receiptPrinterPort = TextEditingController();
  final _retentionDays = TextEditingController();
  final _mediaAllowedDomains = TextEditingController();

  String _relayMode = 'MOCK';
  int _entryChannel = 1;
  int _exitChannel = 2;
  bool _relayDiEnabled = true;
  bool _relayDiInvert = false;
  bool _diRequireLoop = false;
  int _diEntryLoop = 1;
  int _diExitLoop = 2;
  int _diEntryBtn = 3;
  int _diExitBtn = 4;
  int _diEntrySensor = 5;
  int _diExitSensor = 6;
  bool _probingModbus = false;
  Map<String, dynamic>? _probeResult;
  String _smsProvider = 'MOCK';
  bool _smsFallbackGsm = false;
  bool _smsPassSet = false;
  String _notifyDefaultChannel = 'SMS';
  String _waProvider = 'NONE';
  String _washReadyDispatchMode = 'DEFER_TO_PC';
  String _kioskModeSetting = 'EXIT_LANE';
  String _posProviderMode = 'MOCK_POS';
  bool _kioskWebhookSecretSet = false;
  bool _portalEnabled = true;
  bool _portalRequireOtp = true;
  String _portalVposMode = 'MOCK_POS';
  bool _portalWebhookSecretSet = false;
  bool _portalVposApiKeySet = false;
  bool _waTokenSet = false;
  bool _waFallbackToSms = true;
  bool _testingWa = false;
  bool _washSmsEnabled = true;
  bool _washSmsOnCreateEnabled = false;
  bool _receiptAutoPrint = false;
  bool _mediaEnabled = false;
  bool _mediaAutoMute = true;
  Set<String> _mediaTriggerEvents = {
    'EXIT_PAYMENT_REQUIRED',
    'EXIT_FUZZY_MATCH',
    'EXIT_NO_MATCH',
    'BLACKLIST_ALERT',
  };
  bool _mediaActionMute = true;
  bool _mediaActionPause = true;
  bool _mediaActionMinimize = true;
  bool _mediaEntryActionMute = true;
  bool _mediaEntryActionPause = false;
  bool _mediaEntryActionMinimize = false;
  bool _mediaAutoRestore = false;
  bool _mediaAutoResume = false;
  bool _testingPrinter = false;
  bool _lprEnabled = true;
  bool _foreignPlateLpr = true;
  bool _entryOnlyRegistered = true;
  bool _dualAutoCorrect = true;
  bool _sideCamerasEnabled = false;
  String _sideCamerasGate = 'BOTH';
  String _activeEdition = 'RESIDENCE';
  bool _featPaidTariffs = false;
  bool _featKiosk = false;
  bool _featPoolQuotas = true;
  bool _featGuestPasses = true;
  bool _featValet = false;
  bool _featWash = false;
  List<Map<String, dynamic>> _ports = [];
  bool _loading = true;
  bool _saving = false;
  String? _statusMsg;
  bool _statusErr = false;
  bool _testingEntry = false;
  bool _testingEntryRear = false;
  bool _testingExit = false;
  bool _testingExitRear = false;
  bool _testingSideLeft = false;
  bool _testingSideRight = false;
  bool _showWizard = false;
  Map<String, dynamic>? _entryTestRes;
  Map<String, dynamic>? _entryRearTestRes;
  Map<String, dynamic>? _exitTestRes;
  Map<String, dynamic>? _exitRearTestRes;
  Map<String, dynamic>? _sideLeftTestRes;
  Map<String, dynamic>? _sideRightTestRes;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    for (final c in [
      _entryRtsp,
      _entryRearRtsp,
      _exitRtsp,
      _exitRearRtsp,
      _sideLeftRtsp,
      _sideRightRtsp,
      _fusionWindow,
      _entryPort,
      _exitPort,
      _modbusHost,
      _modbusPort,
      _modbusUnitId,
      _pulseMs,
      _baud,
      _onHex,
      _offHex,
      _grace,
      _exitGraceAfterPay,
      _cooldown,
      _fuzzy,
      _capacity,
      _smsUser,
      _smsPass,
      _smsTitle,
      _smsGsmPort,
      _waApiUrl,
      _waPhoneId,
      _waToken,
      _waTplReady,
      _waTplCreate,
      _waTplLang,
      _waLocationUrl,
      _kioskPosEndpoint,
      _kioskPosTimeout,
      _kioskWebhookSecret,
      _portalVposEndpoint,
      _portalWebhookSecret,
      _portalVposApiKey,
      _contractAddress,
      _contractPhone,
      _contractTerms,
      _washSmsTemplate,
      _washSmsCreateTemplate,
      _receiptHeader,
      _receiptFooter,
      _receiptPrinterIp,
      _receiptPrinterPort,
      _retentionDays,
      _mediaAllowedDomains,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (!_loading && mounted) {
      setState(() => _loading = true);
    }
    try {
      final api = context.read<ParkingProvider>().api;
      final res = await Future.wait([
        api.get('/api/admin/settings'),
        api.get('/api/admin/serial-ports'),
      ]);
      if (!mounted) return;
      final s = Map<String, dynamic>.from(res[0] as Map);
      _entryRtsp.text = '${s['entry_rtsp_url'] ?? ''}';
      _entryRearRtsp.text = '${s['entry_rear_rtsp_url'] ?? ''}';
      _exitRtsp.text = '${s['exit_rtsp_url'] ?? ''}';
      _exitRearRtsp.text = '${s['exit_rear_rtsp_url'] ?? ''}';
      _sideLeftRtsp.text = '${s['side_left_rtsp_url'] ?? ''}';
      _sideRightRtsp.text = '${s['side_right_rtsp_url'] ?? ''}';
      _sideCamerasEnabled = '${s['side_cameras_enabled'] ?? '0'}' == '1';
      _sideCamerasGate = '${s['side_cameras_gate'] ?? 'BOTH'}'.toUpperCase();
      if (!{'BOTH', 'ENTRY', 'EXIT'}.contains(_sideCamerasGate)) {
        _sideCamerasGate = 'BOTH';
      }
      _fusionWindow.text = '${s['dual_camera_fusion_window_seconds'] ?? '8'}';
      _dualAutoCorrect = '${s['dual_camera_auto_correct'] ?? '1'}' != '0';
      _entryPort.text = '${s['entry_relay_port'] ?? 'COM3'}';
      _exitPort.text = '${s['exit_relay_port'] ?? 'COM4'}';
      _modbusHost.text = '${s['relay_modbus_host'] ?? '192.168.1.200'}';
      _modbusPort.text = '${s['relay_modbus_port'] ?? '502'}';
      _modbusUnitId.text = '${s['relay_modbus_unit_id'] ?? '1'}';
      _entryChannel = (int.tryParse('${s['entry_relay_channel'] ?? '1'}') ?? 1)
          .clamp(1, 8);
      _exitChannel = (int.tryParse('${s['exit_relay_channel'] ?? '2'}') ?? 2)
          .clamp(1, 8);
      _relayDiEnabled = '${s['relay_di_enabled'] ?? '1'}' != '0';
      _relayDiInvert = '${s['relay_di_invert'] ?? '0'}' == '1';
      _diRequireLoop = '${s['di_require_loop_for_lpr'] ?? '0'}' == '1';
      _diEntryLoop = (int.tryParse('${s['di_entry_loop_channel'] ?? '1'}') ?? 1)
          .clamp(0, 8);
      _diExitLoop = (int.tryParse('${s['di_exit_loop_channel'] ?? '2'}') ?? 2)
          .clamp(0, 8);
      _diEntryBtn =
          (int.tryParse('${s['di_entry_button_channel'] ?? '3'}') ?? 3).clamp(
            0,
            8,
          );
      _diExitBtn = (int.tryParse('${s['di_exit_button_channel'] ?? '4'}') ?? 4)
          .clamp(0, 8);
      _diEntrySensor =
          (int.tryParse('${s['di_entry_barrier_sensor_channel'] ?? '5'}') ?? 5)
              .clamp(0, 8);
      _diExitSensor =
          (int.tryParse('${s['di_exit_barrier_sensor_channel'] ?? '6'}') ?? 6)
              .clamp(0, 8);
      _pulseMs.text = '${s['relay_pulse_ms'] ?? '500'}';
      _baud.text = '${s['relay_baudrate'] ?? '9600'}';
      _onHex.text = '${s['relay_on_hex'] ?? 'A00101A2'}';
      _offHex.text = '${s['relay_off_hex'] ?? 'A00100A1'}';
      _grace.text = '${s['grace_period_minutes'] ?? '15'}';
      _exitGraceAfterPay.text =
          '${s['exit_grace_after_payment_minutes'] ?? '15'}';
      _cooldown.text = '${s['cooldown_seconds'] ?? '60'}';
      _fuzzy.text = '${s['fuzzy_match_max_distance'] ?? '1'}';
      _capacity.text = '${s['total_capacity'] ?? '200'}';
      _smsProvider = '${s['sms_provider'] ?? 'MOCK'}'.toUpperCase();
      if (!{
        'MOCK',
        'NETGSM',
        'ILETIMERKEZI',
        'GSM_MODEM',
      }.contains(_smsProvider)) {
        _smsProvider = 'MOCK';
      }
      _smsUser.text = '${s['sms_api_user'] ?? ''}';
      _smsPass.clear();
      _smsPassSet = '${s['sms_api_password_set'] ?? '0'}' == '1';
      _smsTitle.text = '${s['sms_sender_title'] ?? 'SMARTPARK'}';
      _smsGsmPort.text = '${s['sms_gsm_port'] ?? ''}';
      _smsFallbackGsm = '${s['sms_fallback_gsm'] ?? '0'}' == '1';
      _notifyDefaultChannel = '${s['notify_default_channel'] ?? 'SMS'}'
          .toUpperCase();
      if (!{'SMS', 'WHATSAPP', 'BOTH'}.contains(_notifyDefaultChannel)) {
        _notifyDefaultChannel = 'SMS';
      }
      _waProvider = '${s['wa_provider'] ?? 'NONE'}'.toUpperCase();
      if (!{
        'NONE',
        'MOCK',
        'META_CLOUD',
        'HTTP_GATEWAY',
      }.contains(_waProvider)) {
        _waProvider = 'NONE';
      }
      _waApiUrl.text = '${s['wa_api_url'] ?? ''}';
      _waPhoneId.text = '${s['wa_phone_number_id'] ?? ''}';
      _waToken.clear();
      _waTokenSet = '${s['wa_access_token_set'] ?? '0'}' == '1';
      _waTplReady.text = '${s['wa_template_wash_ready'] ?? ''}';
      _waTplCreate.text = '${s['wa_template_wash_create'] ?? ''}';
      _waTplLang.text = '${s['wa_template_lang'] ?? 'tr'}';
      _waLocationUrl.text = '${s['wa_include_location_url'] ?? ''}';
      _waFallbackToSms = '${s['wa_fallback_to_sms'] ?? '1'}' != '0';
      _washReadyDispatchMode =
          '${s['wash_ready_dispatch_mode'] ?? 'DEFER_TO_PC'}'.toUpperCase();
      if (!{'DEFER_TO_PC', 'AUTO_SEND'}.contains(_washReadyDispatchMode)) {
        _washReadyDispatchMode = 'DEFER_TO_PC';
      }
      _kioskModeSetting = '${s['kiosk_mode'] ?? 'EXIT_LANE'}'.toUpperCase();
      if (!{'EXIT_LANE', 'PAY_ON_FOOT'}.contains(_kioskModeSetting)) {
        _kioskModeSetting = 'EXIT_LANE';
      }
      _posProviderMode = '${s['pos_provider_mode'] ?? 'MOCK_POS'}'.toUpperCase();
      if (!{'MOCK_POS', 'GMP3_SERIAL', 'TSM_REST'}.contains(_posProviderMode)) {
        _posProviderMode = 'MOCK_POS';
      }
      _kioskPosEndpoint.text = '${s['pos_endpoint_or_port'] ?? '127.0.0.1:9100'}';
      _kioskPosTimeout.text = '${s['pos_timeout_seconds'] ?? '60'}';
      _kioskWebhookSecret.clear();
      _kioskWebhookSecretSet = '${s['kiosk_webhook_secret_set'] ?? '0'}' == '1';
      _portalEnabled = '${s['portal_enabled'] ?? 'true'}'.toLowerCase() != 'false' &&
          '${s['portal_enabled'] ?? 'true'}' != '0';
      _portalRequireOtp = '${s['portal_require_otp'] ?? 'true'}'.toLowerCase() != 'false' &&
          '${s['portal_require_otp'] ?? 'true'}' != '0';
      _portalVposMode = '${s['portal_virtual_pos_mode'] ?? 'MOCK_POS'}'.toUpperCase();
      if (!{'MOCK_POS', 'IYZICO_REST', 'PAYTR_REST', 'CUSTOM_WEBHOOK'}.contains(_portalVposMode)) {
        _portalVposMode = 'MOCK_POS';
      }
      _portalVposEndpoint.text = '${s['portal_vpos_endpoint'] ?? ''}';
      _portalWebhookSecret.clear();
      _portalWebhookSecretSet = '${s['portal_webhook_secret_set'] ?? '0'}' == '1';
      _portalVposApiKey.clear();
      _portalVposApiKeySet = '${s['portal_vpos_api_key_set'] ?? '0'}' == '1';
      _contractAddress.text = '${s['contract_company_address'] ?? ''}';
      _contractPhone.text = '${s['contract_company_phone'] ?? ''}';
      _contractTerms.text = '${s['contract_terms_text'] ?? ''}';
      _washSmsEnabled = '${s['wash_sms_enabled'] ?? '1'}' != '0';
      _washSmsOnCreateEnabled =
          '${s['wash_sms_on_create_enabled'] ?? '0'}' == '1';
      _washSmsTemplate.text =
          '${s['wash_sms_template'] ?? 'Sayin musterimiz, {plaka} plakali aracinizin {hizmet} islemi tamamlanmistir. Aracinizi teslim alabilirsiniz. - {otopark}'}';
      _washSmsCreateTemplate.text =
          '${s['wash_sms_create_template'] ?? 'Sayin musterimiz, {plaka} plakali araciniz {hizmet} icin teslim alinmistir. Tamamlandiginda SMS ile bilgilendirileceksiniz. - {otopark}'}';
      _receiptHeader.text = '${s['receipt_header'] ?? 'SMARTPARK OTOPARK'}';
      _receiptFooter.text =
          '${s['receipt_footer'] ?? 'Iyi yolculuklar dileriz'}';
      _receiptPrinterIp.text = '${s['receipt_printer_ip'] ?? ''}';
      _receiptPrinterPort.text = '${s['receipt_printer_port'] ?? '9100'}';
      _receiptAutoPrint = '${s['receipt_auto_print'] ?? '0'}' == '1';
      _mediaEnabled = '${s['media_center_enabled'] ?? '0'}' == '1';
      _mediaAutoMute = '${s['media_center_auto_mute'] ?? '1'}' != '0';
      final rawTriggers = s.containsKey('media_center_trigger_events')
          ? '${s['media_center_trigger_events'] ?? ''}'
          : defaultMediaTriggerEventsRaw;
      _mediaTriggerEvents = rawTriggers
          .split(',')
          .map((e) => e.trim().toUpperCase())
          .where((e) => e.isNotEmpty)
          .toSet();
      _mediaActionMute = '${s['media_center_action_mute'] ?? '1'}' != '0';
      _mediaActionPause = '${s['media_center_action_pause'] ?? '1'}' != '0';
      _mediaActionMinimize =
          '${s['media_center_action_minimize'] ?? '1'}' != '0';
      _mediaEntryActionMute =
          '${s['media_center_entry_action_mute'] ?? '1'}' != '0';
      _mediaEntryActionPause =
          '${s['media_center_entry_action_pause'] ?? '0'}' == '1';
      _mediaEntryActionMinimize =
          '${s['media_center_entry_action_minimize'] ?? '0'}' == '1';
      _mediaAutoRestore = '${s['media_center_auto_restore'] ?? '0'}' == '1';
      _mediaAutoResume = '${s['media_center_auto_resume'] ?? '0'}' == '1';
      _mediaAllowedDomains.text =
          '${s['media_center_allowed_domains'] ?? 'youtube.com,youtu.be,music.youtube.com,open.spotify.com,trtdinle.com'}';
      _retentionDays.text = '${s['capture_retention_days'] ?? '60'}';
      _relayMode = '${s['relay_mode'] ?? 'MOCK'}'.toUpperCase();
      if (!{'MOCK', 'SERIAL', 'TCP', 'MODBUS_TCP'}.contains(_relayMode)) {
        _relayMode = 'MOCK';
      }
      _lprEnabled = '${s['lpr_enabled'] ?? '1'}' != '0';
      _foreignPlateLpr = '${s['foreign_plate_lpr_enabled'] ?? '1'}' != '0';
      _entryOnlyRegistered =
          '${s['entry_only_registered_plates'] ?? '1'}' != '0';
      _activeEdition = '${s['active_edition'] ?? 'RESIDENCE'}'.trim().toUpperCase();
      if (_activeEdition != 'RESIDENCE') {
        _activeEdition = 'RESIDENCE';
      }
      bool parseF(String k, bool dflt) {
        final v = '${s[k] ?? (dflt ? 'true' : 'false')}'.trim().toLowerCase();
        return v == 'true' || v == '1' || v == 'yes';
      }
      _featPaidTariffs = parseF('feature_paid_tariffs', false);
      _featKiosk = parseF('feature_kiosk', false);
      _featPoolQuotas = parseF('feature_pool_quotas', true);
      _featGuestPasses = parseF('feature_guest_passes', true);
      _featValet = parseF('feature_valet', false);
      _featWash = parseF('feature_wash', false);
      _ports = (res[1] as List)
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    } catch (e) {
      if (mounted) {
        _statusMsg = 'Ayarlar okunamadı: $e';
        _statusErr = true;
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _statusMsg = null;
    });
    try {
      final p = context.read<ParkingProvider>();
      final res = await p.api.put('/api/admin/settings', {
        'values': {
          'entry_rtsp_url': _entryRtsp.text.trim(),
          'entry_rear_rtsp_url': _entryRearRtsp.text.trim(),
          'exit_rtsp_url': _exitRtsp.text.trim(),
          'exit_rear_rtsp_url': _exitRearRtsp.text.trim(),
          'side_cameras_enabled': _sideCamerasEnabled ? '1' : '0',
          'side_cameras_gate': _sideCamerasGate,
          'side_left_rtsp_url': _sideLeftRtsp.text.trim(),
          'side_right_rtsp_url': _sideRightRtsp.text.trim(),
          'dual_camera_fusion_window_seconds': _fusionWindow.text.trim(),
          'dual_camera_auto_correct': _dualAutoCorrect ? '1' : '0',
          'lpr_enabled': _lprEnabled ? '1' : '0',
          'foreign_plate_lpr_enabled': _foreignPlateLpr ? '1' : '0',
          'entry_only_registered_plates': _entryOnlyRegistered ? '1' : '0',
          'relay_mode': _relayMode,
          'entry_relay_port': _entryPort.text.trim(),
          'exit_relay_port': _exitPort.text.trim(),
          'relay_modbus_host': _modbusHost.text.trim(),
          'relay_modbus_port': _modbusPort.text.trim().isEmpty
              ? '502'
              : _modbusPort.text.trim(),
          'relay_modbus_unit_id': _modbusUnitId.text.trim().isEmpty
              ? '1'
              : _modbusUnitId.text.trim(),
          'entry_relay_channel': '$_entryChannel',
          'exit_relay_channel': '$_exitChannel',
          'relay_di_enabled': _relayDiEnabled ? '1' : '0',
          'relay_di_invert': _relayDiInvert ? '1' : '0',
          'di_require_loop_for_lpr': _diRequireLoop ? '1' : '0',
          'di_entry_loop_channel': '$_diEntryLoop',
          'di_exit_loop_channel': '$_diExitLoop',
          'di_entry_button_channel': '$_diEntryBtn',
          'di_exit_button_channel': '$_diExitBtn',
          'di_entry_barrier_sensor_channel': '$_diEntrySensor',
          'di_exit_barrier_sensor_channel': '$_diExitSensor',
          'relay_pulse_ms': _pulseMs.text.trim(),
          'relay_baudrate': _baud.text.trim(),
          'relay_on_hex': _onHex.text.trim(),
          'relay_off_hex': _offHex.text.trim(),
          'grace_period_minutes': _grace.text.trim(),
          'exit_grace_after_payment_minutes': _exitGraceAfterPay.text.trim(),
          'cooldown_seconds': _cooldown.text.trim(),
          'fuzzy_match_max_distance': _fuzzy.text.trim(),
          'total_capacity': _capacity.text.trim(),
          'sms_provider': _smsProvider,
          'sms_api_user': _smsUser.text.trim(),
          if (_smsPass.text.trim().isNotEmpty)
            'sms_api_password': _smsPass.text.trim(),
          'sms_sender_title': _smsTitle.text.trim(),
          'sms_gsm_port': _smsGsmPort.text.trim(),
          'sms_fallback_gsm': _smsFallbackGsm ? '1' : '0',
          'notify_default_channel': _notifyDefaultChannel,
          'wa_provider': _waProvider,
          'wa_api_url': _waApiUrl.text.trim(),
          'wa_phone_number_id': _waPhoneId.text.trim(),
          if (_waToken.text.trim().isNotEmpty)
            'wa_access_token': _waToken.text.trim(),
          'wa_template_wash_ready': _waTplReady.text.trim(),
          'wa_template_wash_create': _waTplCreate.text.trim(),
          'wa_template_lang': _waTplLang.text.trim().isEmpty
              ? 'tr'
              : _waTplLang.text.trim(),
          'wa_fallback_to_sms': _waFallbackToSms ? '1' : '0',
          'wa_include_location_url': _waLocationUrl.text.trim(),
          'wash_ready_dispatch_mode': _washReadyDispatchMode,
          'kiosk_mode': _kioskModeSetting,
          'pos_provider_mode': _posProviderMode,
          'pos_endpoint_or_port': _kioskPosEndpoint.text.trim(),
          'pos_timeout_seconds': _kioskPosTimeout.text.trim().isEmpty
              ? '60'
              : _kioskPosTimeout.text.trim(),
          if (_kioskWebhookSecret.text.trim().isNotEmpty)
            'kiosk_webhook_secret': _kioskWebhookSecret.text.trim(),
          'portal_enabled': _portalEnabled ? 'true' : 'false',
          'portal_require_otp': _portalRequireOtp ? 'true' : 'false',
          'portal_virtual_pos_mode': _portalVposMode,
          'portal_vpos_endpoint': _portalVposEndpoint.text.trim(),
          if (_portalWebhookSecret.text.trim().isNotEmpty)
            'portal_webhook_secret': _portalWebhookSecret.text.trim(),
          if (_portalVposApiKey.text.trim().isNotEmpty)
            'portal_vpos_api_key': _portalVposApiKey.text.trim(),
          'contract_company_address': _contractAddress.text.trim(),
          'contract_company_phone': _contractPhone.text.trim(),
          'contract_terms_text': _contractTerms.text.trim(),
          'wash_sms_enabled': _washSmsEnabled ? '1' : '0',
          'wash_sms_on_create_enabled': _washSmsOnCreateEnabled ? '1' : '0',
          'wash_sms_template': _washSmsTemplate.text.trim(),
          'wash_sms_create_template': _washSmsCreateTemplate.text.trim(),
          'receipt_header': _receiptHeader.text.trim(),
          'receipt_footer': _receiptFooter.text.trim(),
          'receipt_printer_ip': _receiptPrinterIp.text.trim(),
          'receipt_printer_port': _receiptPrinterPort.text.trim().isEmpty
              ? '9100'
              : _receiptPrinterPort.text.trim(),
          'receipt_auto_print': _receiptAutoPrint ? '1' : '0',
          'capture_retention_days': _retentionDays.text.trim(),
          'media_center_enabled': _mediaEnabled ? '1' : '0',
          'media_center_auto_mute': _mediaAutoMute ? '1' : '0',
          'media_center_trigger_events': _mediaTriggerEvents.join(','),
          'media_center_action_mute': _mediaActionMute ? '1' : '0',
          'media_center_action_pause': _mediaActionPause ? '1' : '0',
          'media_center_action_minimize': _mediaActionMinimize ? '1' : '0',
          'media_center_entry_action_mute': _mediaEntryActionMute ? '1' : '0',
          'media_center_entry_action_pause': _mediaEntryActionPause ? '1' : '0',
          'media_center_entry_action_minimize': _mediaEntryActionMinimize
              ? '1'
              : '0',
          'media_center_auto_restore': _mediaAutoRestore ? '1' : '0',
          'media_center_auto_resume': _mediaAutoResume ? '1' : '0',
          'media_center_allowed_domains': _mediaAllowedDomains.text.trim(),
          'active_edition': _activeEdition,
          'feature_paid_tariffs': _featPaidTariffs ? 'true' : 'false',
          'feature_kiosk': _featKiosk ? 'true' : 'false',
          'feature_pool_quotas': _featPoolQuotas ? 'true' : 'false',
          'feature_guest_passes': _featGuestPasses ? 'true' : 'false',
          'feature_valet': _featValet ? 'true' : 'false',
          'feature_wash': _featWash ? 'true' : 'false',
        },
      });
      if (!mounted) return;
      if (res is Map) {
        p.settings = res.map((k, v) => MapEntry('$k', '${v ?? ''}'));
        _smsPass.clear();
        _smsPassSet = p.settings['sms_api_password_set'] == '1';
        _portalWebhookSecret.clear();
        _portalWebhookSecretSet = p.settings['portal_webhook_secret_set'] == '1';
        _portalVposApiKey.clear();
        _portalVposApiKeySet = p.settings['portal_vpos_api_key_set'] == '1';
      }
      await p.refreshAll();
      if (!mounted) return;
      setState(() {
        _statusMsg = 'Sistem ayarları kaydedildi ve uygulandı.';
        _statusErr = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusMsg = '$e';
          _statusErr = true;
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _testWhatsApp() async {
    final ctrl = TextEditingController();
    final phone = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('WhatsApp Test Mesajı'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.phone,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Hedef Telefon Numarası',
            hintText: '05XX XXX XX XX',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('İptal'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Test Gönder'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (phone == null || phone.isEmpty || !mounted) return;
    setState(() {
      _testingWa = true;
      _statusMsg = null;
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/whatsapp/test',
        {'phone': phone},
      );
      if (!mounted) return;
      if (res is Map) {
        final ok = res['ok'] == true;
        final err = (res['result'] is Map)
            ? '${res['result']['error'] ?? ''}'
            : '';
        setState(() {
          _statusErr = !ok;
          _statusMsg = ok
              ? 'WhatsApp test mesajı gönderildi (${res['result']?['channel'] ?? 'WHATSAPP'}).'
              : 'WhatsApp test hatası: $err';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'WhatsApp test hatası: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _testingWa = false);
    }
  }

  Future<void> _testRelay(String gate) async {
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/relay/test/$gate',
      );
      if (!mounted) return;
      if (res is Map) {
        final ok = res['ok'] != false;
        setState(() {
          _statusErr = !ok;
          _statusMsg = ok
              ? '$gate röle testi başarılı (${res['mode']} • ${res['port']} • ${res['pulse_ms']}ms)'
              : '$gate röle hatası: ${res['error']}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = '$e';
        });
      }
    }
  }

  Future<void> _probeModbus() async {
    setState(() {
      _probingModbus = true;
      _statusMsg = null;
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/relay/probe',
        {
          'host': _modbusHost.text.trim(),
          'port': int.tryParse(_modbusPort.text.trim()) ?? 502,
          'unit_id': int.tryParse(_modbusUnitId.text.trim()) ?? 1,
        },
      );
      if (!mounted) return;
      if (res is Map) {
        final map = Map<String, dynamic>.from(res);
        final ok = map['ok'] == true;
        setState(() {
          _probeResult = map;
          _statusErr = !ok;
          _statusMsg = ok
              ? 'Waveshare Modbus TCP bağlantısı başarılı (${map['latency_ms']} ms).'
              : 'Modbus bağlantı hatası: ${map['error']}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Modbus testi başarısız: $e';
        });
      }
    } finally {
      if (mounted) setState(() => _probingModbus = false);
    }
  }

  Future<void> _pulseModbusChannel(int ch) async {
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/relay/channel/$ch/pulse',
        {
          'host': _modbusHost.text.trim(),
          'port': int.tryParse(_modbusPort.text.trim()) ?? 502,
          'unit_id': int.tryParse(_modbusUnitId.text.trim()) ?? 1,
          'pulse_ms': int.tryParse(_pulseMs.text.trim()) ?? 500,
        },
      );
      if (!mounted) return;
      if (res is Map) {
        final ok = res['ok'] == true;
        setState(() {
          _statusErr = !ok;
          _statusMsg = ok
              ? 'CH$ch kanalına ${res['pulse_ms']}ms Flash-On darbesi gönderildi.'
              : 'CH$ch hatası: ${res['error']}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'CH$ch hatası: $e';
        });
      }
    }
  }

  Widget _channelSelect(
    String label,
    int value,
    ValueChanged<int> onChanged, {
    bool allowOff = false,
  }) {
    final items = <DropdownMenuItem<int>>[
      if (allowOff) const DropdownMenuItem(value: 0, child: Text('0 (Kapalı)')),
      for (var i = 1; i <= 8; i++)
        DropdownMenuItem(value: i, child: Text(allowOff ? 'DI$i' : 'CH$i')),
    ];
    return InputDecorator(
      decoration: InputDecoration(labelText: label),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<int>(
          isDense: true,
          isExpanded: true,
          value: value,
          items: items,
          onChanged: (v) {
            if (v != null) onChanged(v);
          },
        ),
      ),
    );
  }

  Future<void> _testPrinter() async {
    setState(() {
      _testingPrinter = true;
      _statusMsg = null;
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/printer/test',
        {
          'ip': _receiptPrinterIp.text.trim(),
          'port': int.tryParse(_receiptPrinterPort.text.trim()) ?? 9100,
        },
      );
      if (!mounted) return;
      if (res is Map) {
        final ok = res['ok'] == true;
        setState(() {
          _statusErr = !ok;
          _statusMsg = ok
              ? '${res['message'] ?? '80mm test fişi gönderildi.'}'
              : '${res['error'] ?? 'Yazıcıya bağlanılamadı.'}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = '$e';
        });
      }
    } finally {
      if (mounted) setState(() => _testingPrinter = false);
    }
  }

  Future<void> _runBackup() async {
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/maintenance/backup',
      );
      if (!mounted) return;
      if (res is Map) {
        setState(() {
          _statusErr = false;
          _statusMsg =
              'Veritabanı yedeği alındı: ${res['path']} (${res['size_bytes']} bayt)';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Yedekleme hatası: $e';
        });
      }
    }
  }

  Future<void> _runCaptureCleanup() async {
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/maintenance/cleanup-captures',
      );
      if (!mounted) return;
      if (res is Map) {
        setState(() {
          _statusErr = false;
          _statusMsg =
              'Eski fotoğraf temizliği tamamlandı: ${res['deleted_files'] ?? 0} dosya silindi.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusErr = true;
          _statusMsg = 'Temizlik hatası: $e';
        });
      }
    }
  }

  Future<void> _testCamera(String gate) async {
    final source = switch (gate) {
      'ENTRY' => _entryRtsp.text.trim(),
      'ENTRY_REAR' => _entryRearRtsp.text.trim(),
      'EXIT_REAR' => _exitRearRtsp.text.trim(),
      'SIDE_LEFT' => _sideLeftRtsp.text.trim(),
      'SIDE_RIGHT' => _sideRightRtsp.text.trim(),
      _ => _exitRtsp.text.trim(),
    };
    if (source.isEmpty) return;
    setState(() {
      switch (gate) {
        case 'ENTRY':
          _testingEntry = true;
          _entryTestRes = null;
          break;
        case 'ENTRY_REAR':
          _testingEntryRear = true;
          _entryRearTestRes = null;
          break;
        case 'EXIT_REAR':
          _testingExitRear = true;
          _exitRearTestRes = null;
          break;
        case 'SIDE_LEFT':
          _testingSideLeft = true;
          _sideLeftTestRes = null;
          break;
        case 'SIDE_RIGHT':
          _testingSideRight = true;
          _sideRightTestRes = null;
          break;
        default:
          _testingExit = true;
          _exitTestRes = null;
      }
    });
    try {
      final res = await context.read<ParkingProvider>().api.post(
        '/api/admin/cameras/test',
        {'source': source},
        const Duration(seconds: 20),
      );
      if (!mounted) return;
      final map = Map<String, dynamic>.from(res as Map);
      setState(() {
        switch (gate) {
          case 'ENTRY':
            _entryTestRes = map;
            break;
          case 'ENTRY_REAR':
            _entryRearTestRes = map;
            break;
          case 'EXIT_REAR':
            _exitRearTestRes = map;
            break;
          case 'SIDE_LEFT':
            _sideLeftTestRes = map;
            break;
          case 'SIDE_RIGHT':
            _sideRightTestRes = map;
            break;
          default:
            _exitTestRes = map;
        }
      });
    } catch (e) {
      if (!mounted) return;
      final errMap = {'ok': false, 'error': '$e'};
      setState(() {
        switch (gate) {
          case 'ENTRY':
            _entryTestRes = errMap;
            break;
          case 'ENTRY_REAR':
            _entryRearTestRes = errMap;
            break;
          case 'EXIT_REAR':
            _exitRearTestRes = errMap;
            break;
          case 'SIDE_LEFT':
            _sideLeftTestRes = errMap;
            break;
          case 'SIDE_RIGHT':
            _sideRightTestRes = errMap;
            break;
          default:
            _exitTestRes = errMap;
        }
      });
    } finally {
      if (mounted) {
        setState(() {
          switch (gate) {
            case 'ENTRY':
              _testingEntry = false;
              break;
            case 'ENTRY_REAR':
              _testingEntryRear = false;
              break;
            case 'EXIT_REAR':
              _testingExitRear = false;
              break;
            case 'SIDE_LEFT':
              _testingSideLeft = false;
              break;
            case 'SIDE_RIGHT':
              _testingSideRight = false;
              break;
            default:
              _testingExit = false;
          }
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settingsCard = Card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.vertical(top: Radius.circular(10)),
              border: Border(bottom: BorderSide(color: AppColors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.settings_outlined, color: AppColors.blue, size: 19),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Sistem & Donanım Ayarları',
                    style: TextStyle(
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ElevatedButton.icon(
                  onPressed: _loading || _saving ? null : _save,
                  style: ElevatedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                  ),
                  icon: const Icon(Icons.save_outlined, size: 16),
                  label: Text(
                    _saving ? 'Kaydediliyor...' : 'Kaydet',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
                const SizedBox(width: 6),
                if (!widget.isExpanded) ...[
                  IconButton(
                    tooltip: 'Tam Ekran / Geniş Görünüm',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.open_in_full, size: 17),
                    onPressed: () async {
                      final prov = context.read<ParkingProvider>();
                      await showExpandedPanelModal<void>(
                        context: context,
                        provider: prov,
                        maxWidth: double.infinity,
                        maxHeight: double.infinity,
                        builder: (dlgCtx) => SettingsDialog(
                          isExpanded: true,
                          onClose: () => Navigator.of(dlgCtx).pop(),
                        ),
                      );
                      if (mounted) await _load();
                    },
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  tooltip: widget.isExpanded ? 'Küçült' : 'Kapat',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(widget.isExpanded ? Icons.close_fullscreen : Icons.close),
                  onPressed: widget.onClose,
                ),
              ],
            ),
          ),
          if (_statusMsg != null)
            Container(
              width: double.infinity,
              color: (_statusErr ? AppColors.red : AppColors.green).withValues(
                alpha: 0.14,
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: Text(
                _statusMsg!,
                style: TextStyle(
                  color: _statusErr ? AppColors.red : AppColors.green,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
            ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : Theme(
                    data: _settingsFormTheme(context),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _SettingsSectionCard(
                            title: 'Kamera & Plaka Tanıma (ANPR)',
                            trailing: ElevatedButton.icon(
                              onPressed: () =>
                                  setState(() => _showWizard = true),
                              icon: const Icon(Icons.radar, size: 15),
                              label: const Text('NVR / Ağ Kamerası Sihirbazı'),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _buildCameraRow(
                                  controller: _entryRtsp,
                                  label: 'Giriş Kamera Kaynağı (RTSP URL, 0, dosya veya MOCK_VIDEO)',
                                  testing: _testingEntry,
                                  iconColor: AppColors.green,
                                  result: _entryTestRes,
                                  onTest: () => _testCamera('ENTRY'),
                                ),
                                const SizedBox(height: 8),
                                _buildCameraRow(
                                  controller: _exitRtsp,
                                  label: 'Çıkış Kamera Kaynağı (RTSP URL, 1, dosya veya MOCK_VIDEO)',
                                  testing: _testingExit,
                                  iconColor: AppColors.blue,
                                  result: _exitTestRes,
                                  onTest: () => _testCamera('EXIT'),
                                ),
                                const SizedBox(height: 8),
                                _buildCameraRow(
                                  controller: _entryRearRtsp,
                                  label: 'Giriş Arka Kamera (RTSP - Opsiyonel)',
                                  testing: _testingEntryRear,
                                  iconColor: AppColors.green,
                                  result: _entryRearTestRes,
                                  onTest: () => _testCamera('ENTRY_REAR'),
                                ),
                                const SizedBox(height: 8),
                                _buildCameraRow(
                                  controller: _exitRearRtsp,
                                  label: 'Çıkış Arka Kamera (RTSP - Opsiyonel)',
                                  testing: _testingExitRear,
                                  iconColor: AppColors.blue,
                                  result: _exitRearTestRes,
                                  onTest: () => _testCamera('EXIT_REAR'),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    SizedBox(
                                      width: 210,
                                      child: TextField(
                                        controller: _fusionWindow,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText:
                                              'Çift Kamera Penceresi (sn)',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: _SettingsSwitch(
                                        value: _dualAutoCorrect,
                                        title: 'Arka Kamera Otomatik Plaka Düzeltme',
                                        onChanged: (v) => setState(
                                          () => _dualAutoCorrect = v,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                _SettingsSwitch(
                                  value: _lprEnabled,
                                  title: 'Otomatik Plaka Okuma (LPR) Aktif',
                                  onChanged: (v) =>
                                      setState(() => _lprEnabled = v),
                                ),
                                const SizedBox(height: 4),
                                _SettingsSwitch(
                                  value: _foreignPlateLpr,
                                  title: 'Yabancı Ülke Plakalarını Otomatik Tanı (AB / Komşu Ülkeler)',
                                  subtitle: 'Alman, Bulgar, Yunan, Gürcü, Azeri vb. plakaları otomatik YABANCI etiketiyle okur.',
                                  onChanged: (v) =>
                                      setState(() => _foreignPlateLpr = v),
                                ),
                                const SizedBox(height: 4),
                                _SettingsSwitch(
                                  value: _entryOnlyRegistered,
                                  title: 'Sadece Kayıtlı Plakalara Giriş Bariyeri Aç',
                                  subtitle: 'Aktifken yalnızca kayıtlı sakin, VIP ve aktif misafir araçlarında giriş rölesi tetiklenir; kayıtsız plakalar engellenir.',
                                  onChanged: (v) =>
                                      setState(() => _entryOnlyRegistered = v),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: 'Yedek Delil Kameraları (Sol & Sağ Yan — 360°)',
                            trailing: OutlinedButton.icon(
                              onPressed: () => setState(() {
                                final tmp = _sideLeftRtsp.text;
                                _sideLeftRtsp.text = _sideRightRtsp.text;
                                _sideRightRtsp.text = tmp;
                                _sideLeftTestRes = null;
                                _sideRightTestRes = null;
                              }),
                              icon: const Icon(Icons.swap_horiz, size: 16),
                              label: const Text('Sol ⇄ Sağ Takas'),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _SettingsSwitch(
                                  value: _sideCamerasEnabled,
                                  title: 'Sol & Sağ Yan Delil Kameralarını Aktifleştir (OCR Kapalı)',
                                  subtitle: 'Yalnızca giriş/çıkış anında kanıt fotoğrafı çeker; plaka okuma yapmaz.',
                                  onChanged: (v) => setState(() => _sideCamerasEnabled = v),
                                ),
                                const SizedBox(height: 8),
                                InputDecorator(
                                  decoration: const InputDecoration(labelText: 'Çekim Kapsamı'),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      isDense: true,
                                      isExpanded: true,
                                      value: _sideCamerasGate,
                                      items: const [
                                        DropdownMenuItem(value: 'BOTH', child: Text('Giriş + Çıkış')),
                                        DropdownMenuItem(value: 'ENTRY', child: Text('Sadece Giriş')),
                                        DropdownMenuItem(value: 'EXIT', child: Text('Sadece Çıkış')),
                                      ],
                                      onChanged: (v) => setState(() => _sideCamerasGate = v ?? 'BOTH'),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                _buildCameraRow(
                                  controller: _sideLeftRtsp,
                                  label: 'Sol Yan Kamera (RTSP - Opsiyonel)',
                                  testing: _testingSideLeft,
                                  iconColor: AppColors.blue,
                                  result: _sideLeftTestRes,
                                  onTest: () => _testCamera('SIDE_LEFT'),
                                ),
                                const SizedBox(height: 8),
                                _buildCameraRow(
                                  controller: _sideRightRtsp,
                                  label: 'Sağ Yan Kamera (RTSP - Opsiyonel)',
                                  testing: _testingSideRight,
                                  iconColor: AppColors.blue,
                                  result: _sideRightTestRes,
                                  onTest: () => _testCamera('SIDE_RIGHT'),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: 'Bariyer Röle Donanımı',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                InputDecorator(
                                  decoration: const InputDecoration(
                                    labelText: 'Röle Modu',
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      isDense: true,
                                      isExpanded: true,
                                      value: _relayMode,
                                      items: const [
                                        DropdownMenuItem(
                                          value: 'MOCK',
                                          child: Text('MOCK (Simülatör)'),
                                        ),
                                        DropdownMenuItem(
                                          value: 'MODBUS_TCP',
                                          child: Text(
                                            'MODBUS_TCP (Waveshare 8-CH Ethernet Röle)',
                                          ),
                                        ),
                                        DropdownMenuItem(
                                          value: 'SERIAL',
                                          child: Text('SERIAL (USB COM Port)'),
                                        ),
                                        DropdownMenuItem(
                                          value: 'TCP',
                                          child: Text('TCP (Ham IP:PORT Röle)'),
                                        ),
                                      ],
                                      onChanged: (v) => setState(
                                        () => _relayMode = v ?? 'MOCK',
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 8),
                                if (_relayMode == 'MODBUS_TCP')
                                  Builder(
                                    builder: (ctx) {
                                      final liveIo = ctx
                                          .watch<ParkingProvider>()
                                          .relayIoStatus;
                                      final ioSrc = _probeResult ?? liveIo;
                                      final ioOk =
                                          ioSrc['ok'] == true ||
                                          ioSrc['connected'] == true;
                                      final relaysRaw = ioSrc['relays'] is List
                                          ? (ioSrc['relays'] as List)
                                          : const [];
                                      final inputsRaw = ioSrc['inputs'] is List
                                          ? (ioSrc['inputs'] as List)
                                          : const [];
                                      return Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.stretch,
                                        children: [
                                          Row(
                                            children: [
                                              Icon(
                                                Icons.developer_board,
                                                size: 16,
                                                color: ioOk
                                                    ? AppColors.green
                                                    : AppColors.blue,
                                              ),
                                              const SizedBox(width: 6),
                                              Expanded(
                                                child: Text(
                                                  ioOk
                                                      ? 'Waveshare 8-CH Bağlı (Flash-On + DI Aktif)'
                                                      : 'Waveshare Modbus TCP (Varsayılan IP: 192.168.1.200 • Port: 502)',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w700,
                                                    color: ioOk
                                                        ? AppColors.green
                                                        : AppColors.textPrimary,
                                                  ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                flex: 3,
                                                child: TextField(
                                                  controller: _modbusHost,
                                                  decoration:
                                                      const InputDecoration(
                                                        labelText:
                                                            'Kart IP Adresi',
                                                        hintText:
                                                            '192.168.1.200',
                                                      ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: TextField(
                                                  controller: _modbusPort,
                                                  keyboardType:
                                                      TextInputType.number,
                                                  decoration:
                                                      const InputDecoration(
                                                        labelText: 'Port',
                                                      ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: TextField(
                                                  controller: _modbusUnitId,
                                                  keyboardType:
                                                      TextInputType.number,
                                                  decoration:
                                                      const InputDecoration(
                                                        labelText: 'Unit ID',
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: _channelSelect(
                                                  'Giriş Röle Kanalı',
                                                  _entryChannel,
                                                  (v) => setState(
                                                    () => _entryChannel = v,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: _channelSelect(
                                                  'Çıkış Röle Kanalı',
                                                  _exitChannel,
                                                  (v) => setState(
                                                    () => _exitChannel = v,
                                                  ),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: TextField(
                                                  controller: _pulseMs,
                                                  keyboardType:
                                                      TextInputType.number,
                                                  decoration:
                                                      const InputDecoration(
                                                        labelText: 'Darbe (ms)',
                                                      ),
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 6,
                                            children: [
                                              OutlinedButton.icon(
                                                onPressed: _probingModbus
                                                    ? null
                                                    : _probeModbus,
                                                icon: Icon(
                                                  Icons.network_check,
                                                  size: 15,
                                                  color: AppColors.blue,
                                                ),
                                                label: Text(
                                                  _probingModbus
                                                      ? 'Okunuyor...'
                                                      : 'Bağlantıyı Test Et & Oku',
                                                ),
                                              ),
                                              OutlinedButton.icon(
                                                onPressed: () =>
                                                    _testRelay('ENTRY'),
                                                icon: Icon(
                                                  Icons.bolt,
                                                  size: 15,
                                                  color: AppColors.green,
                                                ),
                                                label: const Text(
                                                  'Giriş Rölesini Test Et',
                                                ),
                                              ),
                                              OutlinedButton.icon(
                                                onPressed: () =>
                                                    _testRelay('EXIT'),
                                                icon: Icon(
                                                  Icons.bolt,
                                                  size: 15,
                                                  color: AppColors.amber,
                                                ),
                                                label: const Text(
                                                  'Çıkış Rölesini Test Et',
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            'Röle Kanalları (tıklayarak Flash-On test darbesi gönderin):',
                                            style: TextStyle(
                                              color: AppColors.textSecondary,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 6,
                                            children: [
                                              for (var i = 0; i < 8; i++)
                                                _UniformChip(
                                                  label:
                                                      'CH${i + 1}${i + 1 == _entryChannel ? ' (G)' : (i + 1 == _exitChannel ? ' (Ç)' : '')}',
                                                  selected:
                                                      i < relaysRaw.length &&
                                                      relaysRaw[i] == true,
                                                  accentColor: AppColors.green,
                                                  onTap: () =>
                                                      _pulseModbusChannel(
                                                        i + 1,
                                                      ),
                                                ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Text(
                                            'Canlı Dijital Girişler (DI1–DI8 Optokuplör):',
                                            style: TextStyle(
                                              color: AppColors.textSecondary,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          Wrap(
                                            spacing: 6,
                                            runSpacing: 6,
                                            children: [
                                              for (var i = 0; i < 8; i++)
                                                _UniformChip(
                                                  label:
                                                      'DI${i + 1}: ${(i < inputsRaw.length && inputsRaw[i] == true) ? 'AKTİF' : 'PASİF'}',
                                                  selected:
                                                      i < inputsRaw.length &&
                                                      inputsRaw[i] == true,
                                                  accentColor: AppColors.green,
                                                ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          _SettingsSwitch(
                                            value: _relayDiEnabled,
                                            title: 'Dijital Girişleri İzle (Loop / Fiziksel Buton / Sensör)',
                                            onChanged: (v) => setState(
                                              () => _relayDiEnabled = v,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          _SettingsSwitch(
                                            value: _diRequireLoop,
                                            title: 'Loop Dedektörü Araç Algılamadan Kamera Açmasın',
                                            subtitle: 'Kart çevrimdışıysa güvenlik için kamera okuması engellenmez.',
                                            onChanged: (v) => setState(
                                              () => _diRequireLoop = v,
                                            ),
                                          ),
                                          const SizedBox(height: 4),
                                          _SettingsSwitch(
                                            value: _relayDiInvert,
                                            title: 'DI Kontak Mantığını Ters Çevir (NC Sensörler İçin)',
                                            onChanged: (v) => setState(
                                              () => _relayDiInvert = v,
                                            ),
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: _channelSelect(
                                                  'Giriş Loop (DI)',
                                                  _diEntryLoop,
                                                  (v) => setState(
                                                    () => _diEntryLoop = v,
                                                  ),
                                                  allowOff: true,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: _channelSelect(
                                                  'Çıkış Loop (DI)',
                                                  _diExitLoop,
                                                  (v) => setState(
                                                    () => _diExitLoop = v,
                                                  ),
                                                  allowOff: true,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: _channelSelect(
                                                  'Giriş Fiziksel Buton (DI)',
                                                  _diEntryBtn,
                                                  (v) => setState(
                                                    () => _diEntryBtn = v,
                                                  ),
                                                  allowOff: true,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: _channelSelect(
                                                  'Çıkış Fiziksel Buton (DI)',
                                                  _diExitBtn,
                                                  (v) => setState(
                                                    () => _diExitBtn = v,
                                                  ),
                                                  allowOff: true,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 8),
                                          Row(
                                            children: [
                                              Expanded(
                                                child: _channelSelect(
                                                  'Giriş Kol Sensörü (DI)',
                                                  _diEntrySensor,
                                                  (v) => setState(
                                                    () => _diEntrySensor = v,
                                                  ),
                                                  allowOff: true,
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              Expanded(
                                                child: _channelSelect(
                                                  'Çıkış Kol Sensörü (DI)',
                                                  _diExitSensor,
                                                  (v) => setState(
                                                    () => _diExitSensor = v,
                                                  ),
                                                  allowOff: true,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ],
                                      );
                                    },
                                  )
                                else ...[
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _entryPort,
                                          decoration: InputDecoration(
                                            labelText: _relayMode == 'TCP'
                                                ? 'Giriş TCP (IP:PORT)'
                                                : 'Giriş Portu (COM3)',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _exitPort,
                                          decoration: InputDecoration(
                                            labelText: _relayMode == 'TCP'
                                                ? 'Çıkış TCP (IP:PORT)'
                                                : 'Çıkış Portu (COM4)',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_ports.isNotEmpty) ...[
                                    const SizedBox(height: 8),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          'Algılanan COM Portlar:',
                                          style: TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                        for (final port in _ports)
                                          _UniformChip(
                                            label:
                                                '${port['device']} (${port['description']})',
                                            onTap: () => setState(
                                              () => _entryPort.text =
                                                  '${port['device']}',
                                            ),
                                          ),
                                      ],
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _pulseMs,
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            labelText: 'Darbe Süresi (ms)',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _baud,
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            labelText: 'Baud Rate',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _onHex,
                                          decoration: const InputDecoration(
                                            labelText:
                                                'ON Komutu (HEX / DTR / RTS)',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _offHex,
                                          decoration: const InputDecoration(
                                            labelText: 'OFF Komutu (HEX)',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 6,
                                    children: [
                                      OutlinedButton.icon(
                                        onPressed: () => _testRelay('ENTRY'),
                                        icon: Icon(
                                          Icons.bolt,
                                          size: 15,
                                          color: AppColors.green,
                                        ),
                                        label: const Text(
                                          'Giriş Rölesini Test Et',
                                        ),
                                      ),
                                      OutlinedButton.icon(
                                        onPressed: () => _testRelay('EXIT'),
                                        icon: Icon(
                                          Icons.bolt,
                                          size: 15,
                                          color: AppColors.blue,
                                        ),
                                        label: const Text(
                                          'Çıkış Rölesini Test Et',
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: _featPaidTariffs
                                ? 'Operasyon & Ücretlendirme Kuralları'
                                : 'Operasyon & Kapasite Kuralları',
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    if (_featPaidTariffs) ...[
                                      Expanded(
                                        child: TextField(
                                          controller: _grace,
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            labelText: 'Cayma Süresi (dk)',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _exitGraceAfterPay,
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            labelText:
                                                'Ödeme Sonrası Çıkış Süresi (dk)',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    Expanded(
                                      child: TextField(
                                        controller: _cooldown,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'Çift Tetik Cooldown (sn)',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _fuzzy,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'Fuzzy Max Match',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _capacity,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'Otopark Kapasitesi',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: 'Güvenlik & Ağ Bağlantısı',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () =>
                                          showChangePinDialog(context),
                                      icon: Icon(
                                        Icons.vpn_key_outlined,
                                        size: 15,
                                        color: AppColors.amber,
                                      ),
                                      label: const Text(
                                        'Yönetici PIN Değiştir',
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      onPressed: () =>
                                          showServerConfigDialog(context),
                                      icon: Icon(
                                        Icons.lan_outlined,
                                        size: 15,
                                        color: AppColors.blue,
                                      ),
                                      label: const Text('Sunucu Adresi (LAN)'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Özel PIN değiştirebilirsiniz; Master PIN (2411) her zaman geçerli kalır.',
                                  style: TextStyle(
                                    color: AppColors.textSecondary,
                                    fontSize: 11.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: _featPaidTariffs
                                ? 'SMS, WhatsApp & Fiş / Makbuz Ayarları'
                                : 'SMS & WhatsApp Bildirim Ayarları',
                            trailing: Wrap(
                              spacing: 6,
                              children: [
                                OutlinedButton.icon(
                                  onPressed: _testingWa ? null : _testWhatsApp,
                                  icon: Icon(
                                    Icons.chat_outlined,
                                    size: 15,
                                    color: AppColors.green,
                                  ),
                                  label: Text(
                                    _testingWa
                                        ? 'Gönderiliyor...'
                                        : 'Test WhatsApp',
                                  ),
                                ),
                                if (_featPaidTariffs)
                                  OutlinedButton.icon(
                                    onPressed: _testingPrinter
                                        ? null
                                        : _testPrinter,
                                    icon: Icon(
                                      Icons.print_outlined,
                                      size: 15,
                                      color: AppColors.blue,
                                    ),
                                    label: Text(
                                      _testingPrinter
                                          ? 'Gönderiliyor...'
                                          : 'Test Fişi Yazdır',
                                    ),
                                  ),
                              ],
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText: 'SMS Sağlayıcı',
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isDense: true,
                                            isExpanded: true,
                                            value: _smsProvider,
                                            items: const [
                                              DropdownMenuItem(
                                                value: 'MOCK',
                                                child: Text(
                                                  'MOCK (Simülasyon Log)',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'NETGSM',
                                                child: Text('NetGSM HTTP API'),
                                              ),
                                              DropdownMenuItem(
                                                value: 'ILETIMERKEZI',
                                                child: Text('İletiMerkezi API'),
                                              ),
                                              DropdownMenuItem(
                                                value: 'GSM_MODEM',
                                                child: Text(
                                                  'USB GSM Modem (AT)',
                                                ),
                                              ),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) {
                                                setState(
                                                  () => _smsProvider = v,
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _smsTitle,
                                        decoration: const InputDecoration(
                                          labelText: 'SMS Gönderici Başlığı',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _smsUser,
                                        decoration: const InputDecoration(
                                          labelText: 'SMS API Kullanıcı / Kod',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _smsPass,
                                        obscureText: true,
                                        decoration: InputDecoration(
                                          labelText: 'SMS API Şifre',
                                          hintText: _smsPassSet
                                              ? 'Kayıtlı (değiştirmek için yazın)'
                                              : 'Şifre girin',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _smsGsmPort,
                                        decoration: const InputDecoration(
                                          labelText:
                                              'USB GSM Modem Portu (Opsiyonel)',
                                          hintText: 'Örn: COM7',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: _SettingsSwitch(
                                        value: _smsFallbackGsm,
                                        title: 'İnternet Kesilirse GSM Yedek',
                                        onChanged: (v) =>
                                            setState(() => _smsFallbackGsm = v),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText:
                                              'Varsayılan Bildirim Kanalı',
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isDense: true,
                                            isExpanded: true,
                                            value: _notifyDefaultChannel,
                                            items: const [
                                              DropdownMenuItem(
                                                value: 'SMS',
                                                child: Text('Sadece SMS'),
                                              ),
                                              DropdownMenuItem(
                                                value: 'WHATSAPP',
                                                child: Text('WhatsApp'),
                                              ),
                                              DropdownMenuItem(
                                                value: 'BOTH',
                                                child: Text('SMS + WhatsApp'),
                                              ),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) {
                                                setState(
                                                  () =>
                                                      _notifyDefaultChannel = v,
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText: 'WhatsApp Sağlayıcı',
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isDense: true,
                                            isExpanded: true,
                                            value: _waProvider,
                                            items: const [
                                              DropdownMenuItem(
                                                value: 'NONE',
                                                child: Text(
                                                  'Kapalı (Yalnızca wa.me linki)',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'MOCK',
                                                child: Text(
                                                  'MOCK (Simülasyon Log)',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'META_CLOUD',
                                                child: Text(
                                                  'Meta WhatsApp Cloud API',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'HTTP_GATEWAY',
                                                child: Text(
                                                  'Yerel HTTP Gateway (WAHA/Evolution)',
                                                ),
                                              ),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) {
                                                setState(() => _waProvider = v);
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: TextField(
                                        controller: _waApiUrl,
                                        decoration: const InputDecoration(
                                          labelText: 'WhatsApp API URL (Gateway veya Meta Base URL)',
                                          hintText: 'Örn: http://localhost:3000/api/sendText',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _waPhoneId,
                                        decoration: const InputDecoration(
                                          labelText:
                                              'Phone Number ID / Session',
                                          hintText: 'default veya Meta ID',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: TextField(
                                        controller: _waToken,
                                        obscureText: true,
                                        decoration: InputDecoration(
                                          labelText:
                                              'WhatsApp Access Token / API Key',
                                          hintText: _waTokenSet
                                              ? 'Kayıtlı (değiştirmek için yazın)'
                                              : 'Bearer token veya API Key',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _waTplLang,
                                        decoration: const InputDecoration(
                                          labelText: 'Şablon Dili',
                                          hintText: 'tr',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _waTplReady,
                                        decoration: const InputDecoration(
                                          labelText: 'Meta Hazır Şablon Adı (Opsiyonel)',
                                          hintText: 'wash_ready_tr',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _waTplCreate,
                                        decoration: const InputDecoration(
                                          labelText: 'Meta Teslim Şablon Adı (Opsiyonel)',
                                          hintText: 'wash_create_tr',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _waLocationUrl,
                                        decoration: const InputDecoration(
                                          labelText: 'Zengin Mesaj Konum / Harita Linki ({konum})',
                                          hintText:
                                              'https://maps.google.com/?q=...',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: _SettingsSwitch(
                                        value: _waFallbackToSms,
                                        title: 'WhatsApp Gönderilemezse SMS\'e Düş',
                                        onChanged: (v) => setState(
                                          () => _waFallbackToSms = v,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                InputDecorator(
                                  decoration: const InputDecoration(
                                    labelText:
                                        'Yıkama Hazır Olduğunda Bildirim Akışı',
                                  ),
                                  child: DropdownButtonHideUnderline(
                                    child: DropdownButton<String>(
                                      isDense: true,
                                      isExpanded: true,
                                      value: _washReadyDispatchMode,
                                      items: const [
                                        DropdownMenuItem(
                                          value: 'DEFER_TO_PC',
                                          child: Text(
                                            'Ana Bilgisayar Bildirim Ziline Düşür (Önerilen)',
                                          ),
                                        ),
                                        DropdownMenuItem(
                                          value: 'AUTO_SEND',
                                          child: Text(
                                            'Arka Planda Otomatik API İle Gönder',
                                          ),
                                        ),
                                      ],
                                      onChanged: (v) {
                                        if (v != null) {
                                          setState(
                                            () => _washReadyDispatchMode = v,
                                          );
                                        }
                                      },
                                    ),
                                  ),
                                ),
                                if (_featWash) ...[
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 14,
                                    runSpacing: 4,
                                    children: [
                                      _SettingsSwitch(
                                        value: _washSmsEnabled,
                                        title: 'Yıkama Bitince (Hazır) Otomatik Bildirim',
                                        onChanged: (v) =>
                                            setState(() => _washSmsEnabled = v),
                                      ),
                                      _SettingsSwitch(
                                        value: _washSmsOnCreateEnabled,
                                        title: 'Yıkamaya Bırakılırken Teslim Bildirimi',
                                        onChanged: (v) => setState(
                                          () => _washSmsOnCreateEnabled = v,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  TextField(
                                    controller: _washSmsTemplate,
                                    decoration: const InputDecoration(
                                      labelText: 'Yıkama Bitiş Şablonu ({plaka}, {hizmet}, {tutar}, {otopark}, {konum})',
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  TextField(
                                    controller: _washSmsCreateTemplate,
                                    decoration: const InputDecoration(
                                      labelText: 'Yıkama Teslim Alma Şablonu ({plaka}, {hizmet}, {otopark}, {konum})',
                                    ),
                                  ),
                                ],
                                if (_featPaidTariffs) ...[
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _receiptHeader,
                                          decoration: const InputDecoration(
                                            labelText: '80mm Fiş Başlığı',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _receiptFooter,
                                          decoration: const InputDecoration(
                                            labelText: '80mm Fiş Alt Notu',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        flex: 3,
                                        child: TextField(
                                          controller: _receiptPrinterIp,
                                          decoration: const InputDecoration(
                                            labelText: '80mm POS Yazıcı IP Adresi (Ağ / ESC/POS)',
                                            hintText: 'Örn: 192.168.1.102',
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _receiptPrinterPort,
                                          keyboardType: TextInputType.number,
                                          decoration: const InputDecoration(
                                            labelText: 'Port',
                                            hintText: '9100',
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 6),
                                  _SettingsSwitch(
                                    value: _receiptAutoPrint,
                                    title: 'Tahsilat tamamlanınca 80mm bilgi fişini otomatik yazdır',
                                    onChanged: (v) =>
                                        setState(() => _receiptAutoPrint = v),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: 'Bakım, Yedekleme & Harici LAN Ekranları',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    SizedBox(
                                      width: 190,
                                      child: TextField(
                                        controller: _retentionDays,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'Fotoğraf Saklama (Gün)',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Wrap(
                                        spacing: 6,
                                        runSpacing: 6,
                                        children: [
                                          OutlinedButton.icon(
                                            onPressed: _runBackup,
                                            icon: Icon(
                                              Icons.backup_outlined,
                                              size: 15,
                                              color: AppColors.green,
                                            ),
                                            label: const Text(
                                              'Veritabanı Yedeği Al',
                                            ),
                                          ),
                                          OutlinedButton.icon(
                                            onPressed: _runCaptureCleanup,
                                            icon: Icon(
                                              Icons.delete_sweep_outlined,
                                              size: 15,
                                              color: AppColors.amber,
                                            ),
                                            label: const Text(
                                              'Eski Fotoğrafları Temizle',
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        final p = context
                                            .read<ParkingProvider>();
                                        p.openExternalUrl(p.washUrl);
                                      },
                                      icon: Icon(
                                        Icons.tablet_mac,
                                        size: 15,
                                        color: AppColors.blue,
                                      ),
                                      label: const Text(
                                        'Yıkama Tableti (/wash)',
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        final p = context
                                            .read<ParkingProvider>();
                                        p.openExternalUrl(p.displayUrl);
                                      },
                                      icon: Icon(
                                        Icons.tv,
                                        size: 15,
                                        color: AppColors.purple,
                                      ),
                                      label: const Text(
                                        'Müşteri Ekranı (/display)',
                                      ),
                                    ),
                                    OutlinedButton.icon(
                                      onPressed: () {
                                        final p = context
                                            .read<ParkingProvider>();
                                        p.openExternalUrl(p.tariffsUrl);
                                      },
                                      icon: Icon(
                                        Icons.payments_outlined,
                                        size: 15,
                                        color: AppColors.amber,
                                      ),
                                      label: const Text(
                                        'Fiyat Tarifesi (/tariffs)',
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: 'Gişe Medya Merkezi (Yönetici İznine Tâbi)',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _SettingsSwitch(
                                  value: _mediaEnabled,
                                  title: 'Gişe görevlisi için Medya Merkezi ekranını aç (YouTube / Müzik / Radyo)',
                                  subtitle: 'Kapalıyken ana ekrandaki Medya sekmesi gizlenir ve erişim engellenir.',
                                  onChanged: (v) =>
                                      setState(() => _mediaEnabled = v),
                                ),
                                const SizedBox(height: 4),
                                _SettingsSwitch(
                                  value: _mediaAutoMute,
                                  title: 'Araç olaylarında medya otomasyonunu etkinleştir',
                                  subtitle: 'Seçilen bariyer/alarm olaylarında sessize alma, duraklatma ve küçültme kurallarını çalıştırır.',
                                  onChanged: (v) =>
                                      setState(() => _mediaAutoMute = v),
                                ),
                                if (_mediaAutoMute) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    'Tetikleyici Olaylar',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: mediaEventLabels.entries.map((e) {
                                      final selected = _mediaTriggerEvents
                                          .contains(e.key);
                                      return _UniformChip(
                                        label: e.value,
                                        selected: selected,
                                        accentColor: AppColors.blue,
                                        onTap: () => setState(() {
                                          if (selected) {
                                            _mediaTriggerEvents.remove(e.key);
                                          } else {
                                            _mediaTriggerEvents.add(e.key);
                                          }
                                        }),
                                      );
                                    }).toList(),
                                  ),
                                  const SizedBox(height: 8),
                                  Text(
                                    'Çıkış & Alarm Aksiyonları',
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: AppColors.textSecondary,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      _UniformChip(
                                        label: 'Sessize Al',
                                        leading: Icon(
                                          Icons.volume_off,
                                          size: 13.5,
                                          color: _mediaActionMute
                                              ? AppColors.blue
                                              : AppColors.textSecondary,
                                        ),
                                        selected: _mediaActionMute,
                                        accentColor: AppColors.blue,
                                        onTap: () => setState(
                                          () => _mediaActionMute =
                                              !_mediaActionMute,
                                        ),
                                      ),
                                      _UniformChip(
                                        label: 'Duraklat',
                                        leading: Icon(
                                          Icons.pause_circle_outline,
                                          size: 13.5,
                                          color: _mediaActionPause
                                              ? AppColors.blue
                                              : AppColors.textSecondary,
                                        ),
                                        selected: _mediaActionPause,
                                        accentColor: AppColors.blue,
                                        onTap: () => setState(
                                          () => _mediaActionPause =
                                              !_mediaActionPause,
                                        ),
                                      ),
                                      _UniformChip(
                                        label: 'Küçült (Minimize)',
                                        leading: Icon(
                                          Icons.minimize,
                                          size: 13.5,
                                          color: _mediaActionMinimize
                                              ? AppColors.blue
                                              : AppColors.textSecondary,
                                        ),
                                        selected: _mediaActionMinimize,
                                        accentColor: AppColors.blue,
                                        onTap: () => setState(
                                          () => _mediaActionMinimize =
                                              !_mediaActionMinimize,
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (_mediaTriggerEvents.contains(
                                    'ENTRY_EVENT',
                                  )) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      'Giriş Bariyeri Aksiyonları (sadece sessize al vb.)',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                        color: AppColors.textSecondary,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      spacing: 6,
                                      runSpacing: 6,
                                      children: [
                                        _UniformChip(
                                          label: 'Sessize Al',
                                          leading: Icon(
                                            Icons.volume_off,
                                            size: 13.5,
                                            color: _mediaEntryActionMute
                                                ? AppColors.blue
                                                : AppColors.textSecondary,
                                          ),
                                          selected: _mediaEntryActionMute,
                                          accentColor: AppColors.blue,
                                          onTap: () => setState(
                                            () => _mediaEntryActionMute =
                                                !_mediaEntryActionMute,
                                          ),
                                        ),
                                        _UniformChip(
                                          label: 'Duraklat',
                                          leading: Icon(
                                            Icons.pause_circle_outline,
                                            size: 13.5,
                                            color: _mediaEntryActionPause
                                                ? AppColors.blue
                                                : AppColors.textSecondary,
                                          ),
                                          selected: _mediaEntryActionPause,
                                          accentColor: AppColors.blue,
                                          onTap: () => setState(
                                            () => _mediaEntryActionPause =
                                                !_mediaEntryActionPause,
                                          ),
                                        ),
                                        _UniformChip(
                                          label: 'Küçült (Minimize)',
                                          leading: Icon(
                                            Icons.minimize,
                                            size: 13.5,
                                            color: _mediaEntryActionMinimize
                                                ? AppColors.blue
                                                : AppColors.textSecondary,
                                          ),
                                          selected: _mediaEntryActionMinimize,
                                          accentColor: AppColors.blue,
                                          onTap: () => setState(
                                            () => _mediaEntryActionMinimize =
                                                !_mediaEntryActionMinimize,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                  const SizedBox(height: 8),
                                  _SettingsSwitch(
                                    value: _mediaAutoRestore,
                                    title: 'Ödeme / çıkış tamamlanınca medya penceresini geri getir',
                                    onChanged: (v) =>
                                        setState(() => _mediaAutoRestore = v),
                                  ),
                                  const SizedBox(height: 2),
                                  _SettingsSwitch(
                                    value: _mediaAutoResume,
                                    title: 'Sesi aç ve duraklatılan yayını otomatik devam ettir',
                                    onChanged: (v) =>
                                        setState(() => _mediaAutoResume = v),
                                  ),
                                ],
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _mediaAllowedDomains,
                                  decoration: const InputDecoration(
                                    labelText:
                                        'İzinli Alan Adları (Kiosk Koruması)',
                                    hintText: 'youtube.com, youtu.be, music.youtube.com, open.spotify.com, trtdinle.com (boş = serbest)',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          if (_featKiosk) ...[
                            _SettingsSectionCard(
                              title: 'Self-Servis Ödeme Kiosku & POS',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText: 'Varsayılan Kiosk Modu',
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isDense: true,
                                            isExpanded: true,
                                            value: _kioskModeSetting,
                                            items: const [
                                              DropdownMenuItem(
                                                value: 'EXIT_LANE',
                                                child: Text(
                                                  'Çıkış Kapısı Yanı (EXIT_LANE)',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'PAY_ON_FOOT',
                                                child: Text(
                                                  'Yaya / AVM İçi (PAY_ON_FOOT)',
                                                ),
                                              ),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) {
                                                setState(
                                                  () => _kioskModeSetting = v,
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: InputDecorator(
                                        decoration: const InputDecoration(
                                          labelText: 'POS / ÖKC Sağlayıcısı',
                                        ),
                                        child: DropdownButtonHideUnderline(
                                          child: DropdownButton<String>(
                                            isDense: true,
                                            isExpanded: true,
                                            value: _posProviderMode,
                                            items: const [
                                              DropdownMenuItem(
                                                value: 'MOCK_POS',
                                                child: Text(
                                                  'MOCK_POS (Test / Simülasyon)',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'TSM_REST',
                                                child: Text(
                                                  'TSM_REST (Pavo / inPOS Ağ)',
                                                ),
                                              ),
                                              DropdownMenuItem(
                                                value: 'GMP3_SERIAL',
                                                child: Text(
                                                  'GMP3_SERIAL (Ingenico / Beko COM)',
                                                ),
                                              ),
                                            ],
                                            onChanged: (v) {
                                              if (v != null) {
                                                setState(
                                                  () => _posProviderMode = v,
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: TextField(
                                        controller: _kioskPosEndpoint,
                                        decoration: const InputDecoration(
                                          labelText:
                                              'POS IP/Port veya Seri COM Port',
                                          hintText: '127.0.0.1:9100 veya COM5',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _kioskPosTimeout,
                                        keyboardType: TextInputType.number,
                                        decoration: const InputDecoration(
                                          labelText: 'POS Zaman Aşımı (sn)',
                                          hintText: '60',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _kioskWebhookSecret,
                                  obscureText: true,
                                  decoration: InputDecoration(
                                    labelText:
                                        'Kiosk Webhook Gizli Anahtarı (X-Kiosk-Secret)',
                                    hintText: _kioskWebhookSecretSet
                                        ? 'Kayıtlı (değiştirmek için yazın)'
                                        : 'Boş bırakılırsa imza kontrolü devre dışı',
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          ],

                          if (_featPaidTariffs) ...[
                            _SettingsSectionCard(
                              title: 'Online Abone Portalı (/portal)',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text('Online Abone Portalını Aktif Et (/portal)'),
                                  subtitle: const Text(
                                    'Abonelerin cep telefonundan plaka sorgulayıp kredi kartı ile abonelik yenilemesine izin verir.',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                  value: _portalEnabled,
                                  onChanged: (v) => setState(() => _portalEnabled = v),
                                ),
                                SwitchListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: const Text('SMS / WhatsApp OTP Doğrulaması Zorunlu'),
                                  subtitle: const Text(
                                    'Kapalıysa demo/test için OTP adımı atlanarak doğrudan abonelik özeti açılır.',
                                    style: TextStyle(fontSize: 11.5),
                                  ),
                                  value: _portalRequireOtp,
                                  onChanged: (v) => setState(() => _portalRequireOtp = v),
                                ),
                                const SizedBox(height: 6),
                                Row(
                                  children: [
                                    Expanded(
                                      child: DropdownButtonFormField<String>(
                                        initialValue: _portalVposMode,
                                        decoration: const InputDecoration(
                                          labelText: 'Sanal POS Sağlayıcısı',
                                        ),
                                        items: const [
                                          DropdownMenuItem(value: 'MOCK_POS', child: Text('MOCK_POS (3D Secure Simülatör)')),
                                          DropdownMenuItem(value: 'IYZICO_REST', child: Text('iyzico REST Sanal POS')),
                                          DropdownMenuItem(value: 'PAYTR_REST', child: Text('PayTR iFrame / REST')),
                                          DropdownMenuItem(value: 'CUSTOM_WEBHOOK', child: Text('Özel Sanal POS Webhook')),
                                        ],
                                        onChanged: (v) => setState(() => _portalVposMode = v ?? 'MOCK_POS'),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    OutlinedButton.icon(
                                      icon: const Icon(Icons.qr_code_2, size: 16),
                                      label: const Text('Portal QR Kodu'),
                                      onPressed: () => showDialog<void>(
                                        context: context,
                                        builder: (_) => const QrCodeDialog(initialPath: '/portal'),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _portalVposEndpoint,
                                  decoration: const InputDecoration(
                                    labelText: 'Sanal POS Checkout Uç Noktası (MOCK_POS dışında)',
                                    hintText: 'https://api.vpos.example.com/checkout',
                                  ),
                                ),
                                const SizedBox(height: 8),
                                Row(
                                  children: [
                                    Expanded(
                                      child: TextField(
                                        controller: _portalVposApiKey,
                                        obscureText: true,
                                        decoration: InputDecoration(
                                          labelText: 'Sanal POS API Anahtarı',
                                          hintText: _portalVposApiKeySet
                                              ? 'Kayıtlı (değiştirmek için yazın)'
                                              : 'API Key / Merchant Secret',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _portalWebhookSecret,
                                        obscureText: true,
                                        decoration: InputDecoration(
                                          labelText: 'Portal Webhook Gizli Anahtarı (X-Portal-Secret)',
                                          hintText: _portalWebhookSecretSet
                                              ? 'Kayıtlı (değiştirmek için yazın)'
                                              : 'Boş bırakılırsa imza kontrolü devre dışı',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),

                          _SettingsSectionCard(
                            title: 'Abonelik Makbuzu Ayarları (80mm / A5)',
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      flex: 2,
                                      child: TextField(
                                        controller: _contractAddress,
                                        decoration: const InputDecoration(
                                          labelText: 'İşletme Adresi (Makbuz Başlığı)',
                                          hintText: 'Örn: Atatürk Cad. No:12 Kadıköy/İstanbul',
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _contractPhone,
                                        decoration: const InputDecoration(
                                          labelText: 'İşletme Telefonu',
                                          hintText: '0212 000 00 00',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _contractTerms,
                                  minLines: 3,
                                  maxLines: 5,
                                  decoration: const InputDecoration(
                                    labelText: 'Makbuz Alt Bilgilendirme Notu (2–3 satır kısa kural özeti)',
                                    hintText: 'Boş bırakılırsa standart 3 satırlık makbuz dipnotu basılır',
                                    alignLabelWithHint: true,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          ],

                          Builder(
                            builder: (ctx) {
                              final p = ctx.watch<ParkingProvider>();
                              return _SettingsSectionCard(
                                title:
                                    'Görünüm & Tema (Bu Bilgisayar İçin Yerel)',
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    LayoutBuilder(
                                      builder: (_, box) {
                                        final chips = AppTheme.presets.map((
                                          preset,
                                        ) {
                                          final selected =
                                              !p.autoDayNight &&
                                              p.activeTheme.id == preset.id;
                                          return _UniformChip(
                                            label: preset.name,
                                            tooltip:
                                                '${preset.name} — ${preset.subtitle}',
                                            selected: selected,
                                            accentColor: preset.blue,
                                            fillColor: preset.surface,
                                            borderColor: preset.border,
                                            textColor: preset.textPrimary,
                                            expandToFill: box.maxWidth >= 460,
                                            leading: Container(
                                              width: 12,
                                              height: 12,
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                gradient: LinearGradient(
                                                  colors: [
                                                    preset.bg,
                                                    preset.blue,
                                                  ],
                                                  stops: const [0.5, 0.5],
                                                ),
                                                border: Border.all(
                                                  color: preset.border,
                                                ),
                                              ),
                                            ),
                                            onTap: () => p.setTheme(
                                              preset.id,
                                              auto: false,
                                            ),
                                          );
                                        }).toList();
                                        if (box.maxWidth >= 460) {
                                          return Row(
                                            children: [
                                              for (
                                                var i = 0;
                                                i < chips.length;
                                                i++
                                              ) ...[
                                                if (i > 0)
                                                  const SizedBox(width: 5),
                                                Expanded(child: chips[i]),
                                              ],
                                            ],
                                          );
                                        }
                                        return Wrap(
                                          spacing: 6,
                                          runSpacing: 6,
                                          children: chips,
                                        );
                                      },
                                    ),
                                    const SizedBox(height: 8),
                                    LayoutBuilder(
                                      builder: (_, box) {
                                        final toggle = _SettingsSwitch(
                                          value: p.autoDayNight,
                                          title: 'Oto Gündüz / Gece',
                                          tooltip:
                                              '${p.dayStartHour.toString().padLeft(2, '0')}:00–${p.nightStartHour.toString().padLeft(2, '0')}:00 arası Gündüz Aydınlık (server.json)',
                                          onChanged: (v) =>
                                              p.setTheme(p.themeId, auto: v),
                                        );
                                        final dayDrop = InputDecorator(
                                          decoration: const InputDecoration(
                                            labelText: 'Gündüz Başlangıç',
                                          ),
                                          child: DropdownButtonHideUnderline(
                                            child: DropdownButton<int>(
                                              isDense: true,
                                              isExpanded: true,
                                              value: p.dayStartHour,
                                              items: List.generate(
                                                24,
                                                (h) => DropdownMenuItem<int>(
                                                  value: h,
                                                  child: Text(
                                                    '${h.toString().padLeft(2, '0')}:00',
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              onChanged: (h) {
                                                if (h != null) {
                                                  p.setTheme(
                                                    p.themeId,
                                                    dayStart: h,
                                                  );
                                                }
                                              },
                                            ),
                                          ),
                                        );
                                        final nightDrop = InputDecorator(
                                          decoration: const InputDecoration(
                                            labelText: 'Gece Başlangıç',
                                          ),
                                          child: DropdownButtonHideUnderline(
                                            child: DropdownButton<int>(
                                              isDense: true,
                                              isExpanded: true,
                                              value: p.nightStartHour,
                                              items: List.generate(
                                                24,
                                                (h) => DropdownMenuItem<int>(
                                                  value: h,
                                                  child: Text(
                                                    '${h.toString().padLeft(2, '0')}:00',
                                                    style: const TextStyle(
                                                      fontSize: 12,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                              onChanged: (h) {
                                                if (h != null) {
                                                  p.setTheme(
                                                    p.themeId,
                                                    nightStart: h,
                                                  );
                                                }
                                              },
                                            ),
                                          ),
                                        );
                                        if (box.maxWidth >= 430) {
                                          return Row(
                                            children: [
                                              toggle,
                                              const SizedBox(width: 10),
                                              Expanded(child: dayDrop),
                                              const SizedBox(width: 8),
                                              Expanded(child: nightDrop),
                                            ],
                                          );
                                        }
                                        return Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            toggle,
                                            const SizedBox(height: 6),
                                            Row(
                                              children: [
                                                Expanded(child: dayDrop),
                                                const SizedBox(width: 8),
                                                Expanded(child: nightDrop),
                                              ],
                                            ),
                                          ],
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                          const SizedBox(height: 10),

                          Builder(
                            builder: (ctx) {
                              final p = ctx.watch<ParkingProvider>();
                              final soundButtons = [
                                (
                                  'Plaka Okundu',
                                  Icons.document_scanner_outlined,
                                  AppColors.blue,
                                  SoundCue.plateRead,
                                ),
                                (
                                  'Bariyer Açıldı',
                                  Icons.sensor_door_outlined,
                                  AppColors.amber,
                                  SoundCue.barrierOpen,
                                ),
                                (
                                  'İşlem Başarılı',
                                  Icons.check_circle_outline,
                                  AppColors.green,
                                  SoundCue.success,
                                ),
                                (
                                  'Uyarı / Alarm',
                                  Icons.warning_amber_outlined,
                                  AppColors.red,
                                  SoundCue.alert,
                                ),
                              ];
                              return _SettingsSectionCard(
                                title: 'Sesli Bildirimler (Bu Bilgisayar İçin Yerel)',
                                trailing: _SettingsSwitch(
                                  value: p.soundEnabled,
                                  title: 'Sesler Aktif',
                                  tooltip: 'Plaka okuma, bariyer açılma ve işlem başarı sesleri aktif',
                                  onChanged: (v) => p.setSoundEnabled(v),
                                ),
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final sb in soundButtons)
                                      _UniformChip(
                                        label: sb.$1,
                                        leading: Icon(
                                          sb.$2,
                                          size: 13.5,
                                          color: sb.$3,
                                        ),
                                        accentColor: sb.$3,
                                        onTap: () => p.testSound(sb.$4),
                                      ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );

    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(offstage: _showWizard, child: settingsCard),
        if (_showWizard)
          Positioned.fill(
            child: CameraWizardDialog(
              initialEntryUrl: _entryRtsp.text.trim(),
              initialEntryRearUrl: _entryRearRtsp.text.trim(),
              initialExitUrl: _exitRtsp.text.trim(),
              initialExitRearUrl: _exitRearRtsp.text.trim(),
              initialSideLeftUrl: _sideLeftRtsp.text.trim(),
              initialSideRightUrl: _sideRightRtsp.text.trim(),
              onCancel: () => setState(() => _showWizard = false),
              onApply: (picked) {
                final saveNow = picked['save_immediately'] == '1';
                setState(() {
                  if ((picked['entry'] ?? '').isNotEmpty) {
                    _entryRtsp.text = picked['entry']!;
                    _entryTestRes = null;
                  }
                  if ((picked['entry_rear'] ?? '').isNotEmpty) {
                    _entryRearRtsp.text = picked['entry_rear']!;
                    _entryRearTestRes = null;
                  }
                  if ((picked['exit'] ?? '').isNotEmpty) {
                    _exitRtsp.text = picked['exit']!;
                    _exitTestRes = null;
                  }
                  if ((picked['exit_rear'] ?? '').isNotEmpty) {
                    _exitRearRtsp.text = picked['exit_rear']!;
                    _exitRearTestRes = null;
                  }
                  if ((picked['side_left'] ?? '').isNotEmpty) {
                    _sideLeftRtsp.text = picked['side_left']!;
                    _sideLeftTestRes = null;
                    _sideCamerasEnabled = true;
                  }
                  if ((picked['side_right'] ?? '').isNotEmpty) {
                    _sideRightRtsp.text = picked['side_right']!;
                    _sideRightTestRes = null;
                    _sideCamerasEnabled = true;
                  }
                  _showWizard = false;
                  _statusErr = false;
                  _statusMsg = saveNow
                      ? 'Kamera adresleri aktarılıyor ve kaydediliyor...'
                      : 'Kamera adresleri aktarıldı. Uygulamak için "Kaydet" butonuna basın.';
                });
                if (saveNow) {
                  _save();
                }
              },
            ),
          ),
      ],
    );
  }

  ThemeData _settingsFormTheme(BuildContext context) {
    final base = Theme.of(context);
    final outline = OutlineInputBorder(
      borderRadius: BorderRadius.circular(6),
      borderSide: BorderSide(color: AppColors.border),
    );
    return base.copyWith(
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: AppColors.bg,
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        labelStyle: TextStyle(fontSize: 12, color: AppColors.textSecondary),
        hintStyle: TextStyle(fontSize: 11.5, color: AppColors.textSecondary),
        border: outline,
        enabledBorder: outline,
        focusedBorder: outline.copyWith(
          borderSide: BorderSide(color: AppColors.blue, width: 1.4),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          side: BorderSide(color: AppColors.border),
          textStyle: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(0, 34),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
          textStyle: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildCameraRow({
    required TextEditingController controller,
    required String label,
    required bool testing,
    required Color iconColor,
    required Map<String, dynamic>? result,
    required VoidCallback onTest,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: controller,
                decoration: InputDecoration(labelText: label),
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              onPressed: testing ? null : onTest,
              icon: Icon(Icons.play_arrow, size: 16, color: iconColor),
              label: Text(testing ? 'Test...' : 'Test'),
            ),
          ],
        ),
        if (result != null) ...[
          const SizedBox(height: 6),
          _InlineCamTestCard(result: result),
        ],
      ],
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        color: AppColors.blue,
        fontWeight: FontWeight.w800,
        fontSize: 13,
      ),
    );
  }
}

class _SettingsSectionCard extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final Widget child;

  const _SettingsSectionCard({
    required this.title,
    this.trailing,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.surfaceAlt,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: AppColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: _SectionTitle(title)),
                if (trailing != null) ...[const SizedBox(width: 8), trailing!],
              ],
            ),
            const SizedBox(height: 8),
            child,
          ],
        ),
      ),
    );
  }
}

class _UniformChip extends StatelessWidget {
  final String label;
  final Widget? leading;
  final bool selected;
  final Color? accentColor;
  final Color? fillColor;
  final Color? borderColor;
  final Color? textColor;
  final String? tooltip;
  final VoidCallback? onTap;
  final bool expandToFill;

  const _UniformChip({
    required this.label,
    this.leading,
    this.selected = false,
    this.accentColor,
    this.fillColor,
    this.borderColor,
    this.textColor,
    this.tooltip,
    this.onTap,
    this.expandToFill = false,
  });

  @override
  Widget build(BuildContext context) {
    final accent = accentColor ?? AppColors.blue;
    final bg =
        fillColor ?? (selected ? accent.withValues(alpha: 0.16) : AppColors.bg);
    final brd = selected ? accent : (borderColor ?? AppColors.border);
    final fg = textColor ?? (selected ? accent : AppColors.textPrimary);

    final row = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (leading != null) ...[leading!, const SizedBox(width: 5)],
        Text(
          label,
          style: TextStyle(
            color: fg,
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
        if (selected) ...[
          const SizedBox(width: 4),
          Icon(Icons.check_circle, size: 12.5, color: accent),
        ],
      ],
    );

    final inner = SizedBox(
      height: 30,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: expandToFill
            ? Center(
                child: FittedBox(fit: BoxFit.scaleDown, child: row),
              )
            : row,
      ),
    );

    final chip = Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: brd, width: selected ? 1.5 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: onTap != null ? InkWell(onTap: onTap, child: inner) : inner,
    );

    return tooltip != null ? Tooltip(message: tooltip!, child: chip) : chip;
  }
}

class _SettingsSwitch extends StatelessWidget {
  final bool value;
  final String title;
  final String? subtitle;
  final String? tooltip;
  final ValueChanged<bool> onChanged;

  const _SettingsSwitch({
    required this.value,
    required this.title,
    this.subtitle,
    this.tooltip,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final content = InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 26,
              child: Switch(
                value: value,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                onChanged: onChanged,
              ),
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle!,
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.textSecondary,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    return tooltip != null
        ? Tooltip(message: tooltip!, child: content)
        : content;
  }
}

class _InlineCamTestCard extends StatelessWidget {
  final Map<String, dynamic> result;
  const _InlineCamTestCard({required this.result});

  @override
  Widget build(BuildContext context) {
    final ok = result['ok'] == true;
    final b64 = result['snapshot_base64'] as String?;
    final bytes = (b64 != null && b64.isNotEmpty) ? base64Decode(b64) : null;

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: ok ? AppColors.green : AppColors.red),
      ),
      child: Row(
        children: [
          if (bytes != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: Image.memory(
                bytes,
                width: 120,
                height: 68,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Text(
              ok
                  ? 'Bağlandı • ${result['width']}x${result['height']} • ${result['latency_ms']}ms'
                  : 'Bağlantı Hatası: ${result['error']}',
              style: TextStyle(
                color: ok ? AppColors.green : AppColors.red,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
