-- SmartPark LPR - MySQL şeması (WampServer / MySQL 5.7+ / MariaDB 10.3+ uyumlu)
-- Not: Backend açılışında bu tablolar ve eksik kolonlar otomatik oluşturulur.

CREATE DATABASE IF NOT EXISTS `smartpark_db` CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE `smartpark_db`;

CREATE TABLE IF NOT EXISTS `parking_sessions` (
  `id` BIGINT NOT NULL AUTO_INCREMENT,
  `plate_number` VARCHAR(20) NOT NULL,
  `raw_ocr_text` VARCHAR(30) NULL,
  `confidence` FLOAT NULL,
  `entry_time` DATETIME NOT NULL,
  `exit_time` DATETIME NULL,
  `duration_minutes` INT NOT NULL DEFAULT 0,
  `day_minutes` INT NOT NULL DEFAULT 0,
  `night_minutes` INT NOT NULL DEFAULT 0,
  `day_fee` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `night_fee` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `calculated_fee` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `service_fee` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `paid_amount` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `paid_at` DATETIME NULL,
  `payment_status` VARCHAR(20) NOT NULL DEFAULT 'UNPAID',
  `locked_by_kiosk` VARCHAR(50) NULL,
  `lock_expires_at` DATETIME NULL,
  `exit_deadline` DATETIME NULL,
  `pos_tx_id` VARCHAR(64) NULL,
  `tax_id` VARCHAR(11) NULL,
  `payment_method` VARCHAR(24) NULL,
  `payment_source` VARCHAR(24) NULL,
  `prepay_amount` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `prepay_method` VARCHAR(20) NULL,
  `prepay_source` VARCHAR(24) NULL,
  `collector_label` VARCHAR(60) NULL,
  `entry_image_path` VARCHAR(255) NULL,
  `exit_image_path` VARCHAR(255) NULL,
  `entry_rear_image_path` VARCHAR(255) NULL,
  `exit_rear_image_path` VARCHAR(255) NULL,
  `entry_left_image_path` VARCHAR(255) NULL,
  `entry_right_image_path` VARCHAR(255) NULL,
  `exit_left_image_path` VARCHAR(255) NULL,
  `exit_right_image_path` VARCHAR(255) NULL,
  `entry_rear_plate` VARCHAR(20) NULL,
  `exit_rear_plate` VARCHAR(20) NULL,
  `dual_verified` BOOLEAN NOT NULL DEFAULT FALSE,
  `subscriber_id` INT NULL,
  `shift_id` BIGINT NULL,
  `key_slot` VARCHAR(30) NULL,
  `is_foreign_plate` BOOLEAN NOT NULL DEFAULT FALSE,
  `status` ENUM('ACTIVE','COMPLETED','CANCELLED') NOT NULL DEFAULT 'ACTIVE',
  PRIMARY KEY (`id`),
  INDEX `ix_parking_sessions_plate_number` (`plate_number`),
  INDEX `ix_parking_sessions_entry_time` (`entry_time`),
  INDEX `ix_parking_sessions_status` (`status`),
  INDEX `ix_parking_sessions_subscriber_id` (`subscriber_id`),
  INDEX `ix_parking_sessions_shift_id` (`shift_id`),
  INDEX `ix_parking_sessions_payment_status` (`payment_status`),
  INDEX `ix_sessions_status_plate` (`status`, `plate_number`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `payment_transactions` (
  `tx_id` VARCHAR(64) NOT NULL,
  `session_id` BIGINT NOT NULL,
  `kiosk_id` VARCHAR(50) NOT NULL,
  `kiosk_mode` VARCHAR(20) NOT NULL DEFAULT 'EXIT_LANE',
  `plate_number` VARCHAR(20) NOT NULL,
  `amount` DECIMAL(10,2) NOT NULL,
  `status` VARCHAR(24) NOT NULL DEFAULT 'WAITING_FOR_CARD',
  `provider_mode` VARCHAR(24) NOT NULL DEFAULT 'MOCK_POS',
  `approval_code` VARCHAR(32) NULL,
  `receipt_no` VARCHAR(32) NULL,
  `tax_id` VARCHAR(11) NULL,
  `raw_response` TEXT NULL,
  `created_at` DATETIME NOT NULL,
  `updated_at` DATETIME NOT NULL,
  PRIMARY KEY (`tx_id`),
  INDEX `ix_payment_transactions_session_id` (`session_id`),
  INDEX `ix_payment_transactions_plate_number` (`plate_number`),
  INDEX `ix_payment_transactions_status` (`status`),
  INDEX `ix_payment_transactions_created_at` (`created_at`),
  CONSTRAINT `fk_payment_transactions_session`
    FOREIGN KEY (`session_id`) REFERENCES `parking_sessions` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `tariffs` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(50) NOT NULL,
  `min_minutes` INT NOT NULL,
  `max_minutes` INT NOT NULL,
  `price` DECIMAL(10,2) NOT NULL,
  `is_daily_cap` BOOLEAN NOT NULL DEFAULT FALSE,
  PRIMARY KEY (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `tariff_profiles` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `code` ENUM('DAY','NIGHT') NOT NULL,
  `name` VARCHAR(50) NOT NULL,
  `start_time` TIME NOT NULL,
  `end_time` TIME NOT NULL,
  `is_flat_rate` BOOLEAN NOT NULL DEFAULT FALSE,
  `flat_price` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `daily_cap_price` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  PRIMARY KEY (`id`),
  UNIQUE INDEX `ix_tariff_profiles_code` (`code`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `tariff_tiers` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `profile_id` INT NOT NULL,
  `min_minutes` INT NOT NULL,
  `max_minutes` INT NOT NULL,
  `price` DECIMAL(10,2) NOT NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_tariff_tiers_profile_id` (`profile_id`),
  CONSTRAINT `fk_tariff_tiers_profile`
    FOREIGN KEY (`profile_id`) REFERENCES `tariff_profiles` (`id`) ON DELETE CASCADE
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `subscribers` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `plate_number` VARCHAR(20) NOT NULL,
  `owner_name` VARCHAR(100) NULL,
  `phone` VARCHAR(20) NULL,
  `start_date` DATE NOT NULL,
  `end_date` DATE NOT NULL,
  `is_indefinite` BOOLEAN NOT NULL DEFAULT FALSE,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `max_concurrent_vehicles` INT NOT NULL DEFAULT 1,
  `sms_allowed` BOOLEAN NOT NULL DEFAULT TRUE,
  `preferred_notify_channel` VARCHAR(16) NOT NULL DEFAULT 'SMS',
  `tax_id` VARCHAR(11) NULL,
  `contract_fee` DECIMAL(10,2) NULL,
  `group_id` INT NULL,
  PRIMARY KEY (`id`),
  UNIQUE INDEX `ix_subscribers_plate_number` (`plate_number`),
  INDEX `ix_subscribers_group_id` (`group_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `site_blocks` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(80) NOT NULL,
  `block_type` VARCHAR(24) NOT NULL DEFAULT 'RESIDENCE',
  `default_quota` INT NOT NULL DEFAULT 1,
  `default_overflow_policy` VARCHAR(24) NOT NULL DEFAULT 'BLOCK_ENTRY',
  `sort_order` INT NOT NULL DEFAULT 0,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE INDEX `ix_site_blocks_name` (`name`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `subscriber_groups` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `block_id` INT NULL,
  `unit_no` VARCHAR(32) NULL,
  `name` VARCHAR(120) NOT NULL,
  `group_type` VARCHAR(24) NOT NULL DEFAULT 'CORPORATE',
  `max_concurrent_vehicles` INT NOT NULL DEFAULT 1,
  `overflow_policy` VARCHAR(24) NOT NULL DEFAULT 'HOURLY_TARIFF',
  `contact_name` VARCHAR(100) NULL,
  `contact_phone` VARCHAR(25) NULL,
  `tax_id` VARCHAR(11) NULL,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_subscriber_groups_block_id` (`block_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `guest_passes` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `plate_number` VARCHAR(20) NOT NULL,
  `host_name` VARCHAR(100) NOT NULL,
  `pass_type` VARCHAR(24) NOT NULL DEFAULT 'FREE_WINDOW',
  `discount_minutes` INT NOT NULL DEFAULT 0,
  `valid_from` DATETIME NOT NULL,
  `valid_until` DATETIME NOT NULL,
  `is_used` BOOLEAN NOT NULL DEFAULT FALSE,
  `receipt_no` VARCHAR(120) NULL,
  `receipt_amount` DECIMAL(10,2) NULL,
  `store_name` VARCHAR(100) NULL,
  `rule_id` INT NULL,
  `waived_amount` DECIMAL(10,2) NULL,
  `created_by` VARCHAR(64) NOT NULL,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_guest_passes_plate_number` (`plate_number`),
  INDEX `ix_guest_passes_receipt_no` (`receipt_no`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `validation_rules` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(100) NOT NULL,
  `min_amount` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `benefit_type` VARCHAR(24) NOT NULL DEFAULT 'DISCOUNT_MINUTES',
  `discount_minutes` INT NOT NULL DEFAULT 0,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `sort_order` INT NOT NULL DEFAULT 0,
  PRIMARY KEY (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `validation_receipts` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `receipt_no` VARCHAR(64) NOT NULL,
  `guest_pass_id` INT NOT NULL,
  `plate_number` VARCHAR(20) NOT NULL,
  `store_name` VARCHAR(100) NULL,
  `amount` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE INDEX `ix_validation_receipts_receipt_no` (`receipt_no`),
  INDEX `ix_validation_receipts_guest_pass_id` (`guest_pass_id`),
  INDEX `ix_validation_receipts_plate_number` (`plate_number`),
  INDEX `ix_validation_receipts_created_at` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `valet_tickets` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `session_id` BIGINT NOT NULL,
  `plate_number` VARCHAR(20) NOT NULL,
  `ticket_code` VARCHAR(32) NOT NULL,
  `customer_phone` VARCHAR(25) NULL,
  `key_hook_no` VARCHAR(20) NULL,
  `parking_zone` VARCHAR(40) NULL,
  `valet_staff` VARCHAR(64) NULL,
  `status` VARCHAR(24) NOT NULL DEFAULT 'PARKED',
  `requested_at` DATETIME NULL,
  `ready_at` DATETIME NULL,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_valet_tickets_session_id` (`session_id`),
  INDEX `ix_valet_tickets_plate_number` (`plate_number`),
  UNIQUE INDEX `ix_valet_tickets_ticket_code` (`ticket_code`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `subscriber_plates` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `subscriber_id` INT NOT NULL,
  `plate_number` VARCHAR(20) NOT NULL,
  `plate_type` ENUM('PRIMARY','SUBSTITUTE','SECONDARY') NOT NULL DEFAULT 'SUBSTITUTE',
  `valid_from` DATE NULL,
  `valid_until` DATE NULL,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `notes` VARCHAR(200) NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_subscriber_plates_subscriber_id` (`subscriber_id`),
  INDEX `ix_subscriber_plates_plate_number` (`plate_number`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `special_plates` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `plate_number` VARCHAR(20) NOT NULL,
  `list_type` ENUM('BLACKLIST','WHITELIST') NOT NULL,
  `reason` VARCHAR(200) NULL,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  UNIQUE INDEX `ix_special_plates_plate_number` (`plate_number`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `service_catalog` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(80) NOT NULL,
  `category` VARCHAR(30) NOT NULL DEFAULT 'WASH',
  `guest_price` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `subscriber_price` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  PRIMARY KEY (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `subscriber_entitlements` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `subscriber_id` INT NOT NULL,
  `service_id` INT NOT NULL,
  `monthly_quota` INT NOT NULL DEFAULT 0,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  PRIMARY KEY (`id`),
  INDEX `ix_subscriber_entitlements_subscriber_id` (`subscriber_id`),
  INDEX `ix_subscriber_entitlements_service_id` (`service_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `service_orders` (
  `id` BIGINT NOT NULL AUTO_INCREMENT,
  `session_id` BIGINT NULL,
  `subscriber_id` INT NULL,
  `plate_number` VARCHAR(20) NOT NULL,
  `service_id` INT NOT NULL,
  `service_name` VARCHAR(80) NOT NULL,
  `unit_price` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `discount_type` ENUM('NONE','QUOTA_FREE','SUBSCRIBER_RATE','MANUAL') NOT NULL DEFAULT 'NONE',
  `amount_due` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `payment_status` ENUM('UNPAID_AT_EXIT','PAID_AT_STATION','WAIVED','PAID_AT_EXIT') NOT NULL DEFAULT 'UNPAID_AT_EXIT',
  `work_status` ENUM('PENDING','IN_PROGRESS','READY','DELIVERED') NOT NULL DEFAULT 'PENDING',
  `customer_phone` VARCHAR(25) NULL,
  `notify_sms` BOOLEAN NOT NULL DEFAULT TRUE,
  `notify_channel` VARCHAR(16) NOT NULL DEFAULT 'SMS',
  `sms_sent` BOOLEAN NOT NULL DEFAULT FALSE,
  `sms_sent_at` DATETIME NULL,
  `sms_status` VARCHAR(20) NULL,
  `sms_error` VARCHAR(255) NULL,
  `notes` VARCHAR(200) NULL,
  `created_at` DATETIME NOT NULL,
  `completed_at` DATETIME NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_service_orders_session_id` (`session_id`),
  INDEX `ix_service_orders_subscriber_id` (`subscriber_id`),
  INDEX `ix_service_orders_plate_number` (`plate_number`),
  INDEX `ix_service_orders_created_at` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `sms_logs` (
  `id` BIGINT NOT NULL AUTO_INCREMENT,
  `recipient_phone` VARCHAR(25) NOT NULL,
  `recipient_name` VARCHAR(100) NULL,
  `plate_number` VARCHAR(20) NULL,
  `category` ENUM('EMERGENCY','REMINDER','CUSTOM') NOT NULL DEFAULT 'CUSTOM',
  `channel` VARCHAR(32) NOT NULL DEFAULT 'MOCK',
  `message` VARCHAR(500) NOT NULL,
  `status` ENUM('SENT','FAILED') NOT NULL,
  `error` VARCHAR(255) NULL,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_sms_logs_created_at` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `shifts` (
  `id` BIGINT NOT NULL AUTO_INCREMENT,
  `operator_name` VARCHAR(80) NOT NULL,
  `opened_at` DATETIME NOT NULL,
  `closed_at` DATETIME NULL,
  `opening_cash` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `expected_cash` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `expected_pos` DECIMAL(10,2) NOT NULL DEFAULT '0.00',
  `counted_cash` DECIMAL(10,2) NULL,
  `cash_diff` DECIMAL(10,2) NULL,
  `manual_opens` INT NOT NULL DEFAULT 0,
  `exempt_count` INT NOT NULL DEFAULT 0,
  `notes` VARCHAR(255) NULL,
  `status` ENUM('OPEN','CLOSED') NOT NULL DEFAULT 'OPEN',
  PRIMARY KEY (`id`),
  INDEX `ix_shifts_status` (`status`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `barrier_logs` (
  `id` BIGINT NOT NULL AUTO_INCREMENT,
  `gate` ENUM('ENTRY','EXIT') NOT NULL,
  `trigger_source` ENUM('AUTO_LPR','AUTO_GRACE','AUTO_SUBSCRIBER','OPERATOR_PAID','MANUAL_OVERRIDE') NOT NULL,
  `plate_number` VARCHAR(20) NULL,
  `image_path` VARCHAR(255) NULL,
  `rear_image_path` VARCHAR(255) NULL,
  `notes` VARCHAR(255) NULL,
  `created_at` DATETIME NOT NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_barrier_logs_created_at` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `system_settings` (
  `setting_key` VARCHAR(50) NOT NULL,
  `setting_value` VARCHAR(255) NULL,
  PRIMARY KEY (`setting_key`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `subscription_plans` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `name` VARCHAR(80) NOT NULL,
  `duration_days` INT NOT NULL,
  `price` DECIMAL(10,2) NOT NULL DEFAULT 0.00,
  `wash_quota_included` INT NOT NULL DEFAULT 0,
  `is_active` BOOLEAN NOT NULL DEFAULT TRUE,
  `sort_order` INT NOT NULL DEFAULT 0,
  PRIMARY KEY (`id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `subscription_renewals` (
  `tx_id` VARCHAR(64) NOT NULL,
  `subscriber_id` INT NOT NULL,
  `plate_number` VARCHAR(20) NOT NULL,
  `plan_id` INT NOT NULL,
  `duration_days` INT NOT NULL,
  `amount` DECIMAL(10,2) NOT NULL,
  `previous_end_date` DATE NOT NULL,
  `new_end_date` DATE NOT NULL,
  `status` VARCHAR(24) NOT NULL DEFAULT 'PENDING',
  `provider_mode` VARCHAR(24) NOT NULL DEFAULT 'MOCK_POS',
  `approval_code` VARCHAR(32) NULL,
  `tax_id` VARCHAR(11) NULL,
  `shift_id` BIGINT NULL,
  `created_at` DATETIME NOT NULL,
  `updated_at` DATETIME NOT NULL,
  PRIMARY KEY (`tx_id`),
  INDEX `ix_sub_renewals_sub` (`subscriber_id`),
  INDEX `ix_sub_renewals_plate` (`plate_number`),
  INDEX `ix_sub_renewals_status` (`status`),
  INDEX `ix_sub_renewals_shift` (`shift_id`),
  INDEX `ix_sub_renewals_created` (`created_at`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

CREATE TABLE IF NOT EXISTS `portal_otp_sessions` (
  `id` INT NOT NULL AUTO_INCREMENT,
  `plate_number` VARCHAR(20) NOT NULL,
  `phone_number` VARCHAR(25) NOT NULL,
  `otp_code_hash` VARCHAR(128) NOT NULL,
  `session_token` VARCHAR(64) NULL,
  `attempts` INT NOT NULL DEFAULT 0,
  `expires_at` DATETIME NOT NULL,
  `verified_at` DATETIME NULL,
  PRIMARY KEY (`id`),
  INDEX `ix_portal_otp_plate` (`plate_number`),
  INDEX `ix_portal_otp_token` (`session_token`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4;

-- Varsayılan kademeli tarifeler
INSERT INTO `tariffs` (`name`, `min_minutes`, `max_minutes`, `price`, `is_daily_cap`)
SELECT * FROM (
  SELECT '0-15 Dk Ücretsiz' AS n, 0 AS a, 15 AS b, 0.00 AS p, FALSE AS c UNION ALL
  SELECT '0-1 Saat', 16, 60, 50.00, FALSE UNION ALL
  SELECT '1-3 Saat', 61, 180, 90.00, FALSE UNION ALL
  SELECT '3-6 Saat', 181, 360, 130.00, FALSE UNION ALL
  SELECT '6-12 Saat', 361, 720, 180.00, FALSE UNION ALL
  SELECT '12-24 Saat (Günlük Tavan)', 721, 1440, 250.00, TRUE
) AS seed
WHERE NOT EXISTS (SELECT 1 FROM `tariffs`);

-- Varsayılan Gündüz/Gece tarife profilleri ve kademeleri
INSERT IGNORE INTO `tariff_profiles` (`id`, `code`, `name`, `start_time`, `end_time`, `is_flat_rate`, `flat_price`, `daily_cap_price`) VALUES
  (1, 'DAY', 'Gündüz Tarifesi', '06:00:00', '20:00:00', FALSE, 0.00, 280.00),
  (2, 'NIGHT', 'Gece Tarifesi', '20:00:00', '06:00:00', FALSE, 100.00, 100.00);

INSERT INTO `tariff_tiers` (`profile_id`, `min_minutes`, `max_minutes`, `price`)
SELECT * FROM (
  SELECT 1 AS pid, 0 AS mn, 60 AS mx, 80.00 AS pr UNION ALL
  SELECT 1, 61, 180, 140.00 UNION ALL
  SELECT 1, 181, 360, 200.00 UNION ALL
  SELECT 1, 361, 840, 280.00 UNION ALL
  SELECT 2, 0, 60, 40.00 UNION ALL
  SELECT 2, 61, 180, 70.00 UNION ALL
  SELECT 2, 181, 600, 100.00
) AS tier_seed
WHERE NOT EXISTS (SELECT 1 FROM `tariff_tiers`);

-- Varsayılan ek hizmetler
INSERT INTO `service_catalog` (`name`, `category`, `guest_price`, `subscriber_price`, `is_active`)
SELECT * FROM (
  SELECT 'Dış Yıkama' AS n, 'WASH' AS c, 250.00 AS gp, 150.00 AS sp, TRUE AS a UNION ALL
  SELECT 'İç-Dış Yıkama', 'WASH', 450.00, 300.00, TRUE UNION ALL
  SELECT 'Detaylı Temizlik', 'WASH', 1500.00, 1200.00, TRUE UNION ALL
  SELECT 'EV Şarj (Saatlik)', 'EV_CHARGE', 120.00, 100.00, TRUE
) AS svc_seed
WHERE NOT EXISTS (SELECT 1 FROM `service_catalog`);

-- Varsayılan abonelik yenileme paketleri
INSERT INTO `subscription_plans` (`name`, `duration_days`, `price`, `wash_quota_included`, `is_active`, `sort_order`)
SELECT * FROM (
  SELECT 'Aylık Standart Abonelik' AS n, 30 AS d, 1500.00 AS p, 1 AS w, TRUE AS a, 1 AS s UNION ALL
  SELECT '3 Aylık Avantajlı Paket', 90, 4000.00, 3, TRUE, 2 UNION ALL
  SELECT 'Yıllık Kurumsal Abonelik', 365, 14000.00, 12, TRUE, 3
) AS plan_seed
WHERE NOT EXISTS (SELECT 1 FROM `subscription_plans`);

-- Varsayılan AVM alışveriş doğrulama kuralları
INSERT INTO `validation_rules` (`name`, `min_amount`, `benefit_type`, `discount_minutes`, `is_active`, `sort_order`)
SELECT * FROM (
  SELECT '500 TL+ Alışveriş — 2 Saat Ücretsiz' AS n, 500.00 AS m, 'DISCOUNT_MINUTES' AS b, 120 AS dm, TRUE AS a, 1 AS s UNION ALL
  SELECT '1.000 TL+ Alışveriş — 4 Saat Ücretsiz', 1000.00, 'DISCOUNT_MINUTES', 240, TRUE, 2 UNION ALL
  SELECT '1.500 TL+ Alışveriş — Tam Ücretsiz Çıkış', 1500.00, 'FREE_EXIT', 0, TRUE, 3
) AS val_seed
WHERE NOT EXISTS (SELECT 1 FROM `validation_rules`);

-- Varsayılan sistem ayarları
INSERT IGNORE INTO `system_settings` (`setting_key`, `setting_value`) VALUES
  ('entry_rtsp_url', 'MOCK_VIDEO'),
  ('exit_rtsp_url', 'MOCK_VIDEO'),
  ('entry_relay_port', 'COM3'),
  ('exit_relay_port', 'COM4'),
  ('relay_mode', 'MOCK'),
  ('cooldown_seconds', '60'),
  ('grace_period_minutes', '15'),
  ('exit_grace_after_payment_minutes', '15'),
  ('fuzzy_match_max_distance', '1'),
  ('relay_pulse_ms', '500'),
  ('relay_baudrate', '9600'),
  ('relay_on_hex', 'A00101A2'),
  ('relay_off_hex', 'A00100A1'),
  ('total_capacity', '200'),
  ('lpr_enabled', '1'),
  ('admin_pin_hash', ''),
  ('capture_retention_days', '60'),
  ('auto_backup_enabled', '1'),
  ('backup_dir', ''),
  ('sms_provider', 'MOCK'),
  ('sms_api_user', ''),
  ('sms_api_password', ''),
  ('sms_sender_title', 'SMARTPARK'),
  ('sms_gsm_port', ''),
  ('sms_fallback_gsm', '0'),
  ('notify_default_channel', 'SMS'),
  ('wa_provider', 'NONE'),
  ('wa_api_url', ''),
  ('wa_phone_number_id', ''),
  ('wa_access_token', ''),
  ('wa_template_wash_ready', ''),
  ('wa_template_wash_create', ''),
  ('wa_template_lang', 'tr'),
  ('wa_fallback_to_sms', '1'),
  ('wa_include_location_url', ''),
  ('wash_ready_dispatch_mode', 'DEFER_TO_PC'),
  ('receipt_header', 'SMARTPARK OTOPARK'),
  ('receipt_footer', 'Iyi yolculuklar dileriz'),
  ('entry_rear_rtsp_url', ''),
  ('exit_rear_rtsp_url', ''),
  ('side_cameras_enabled', '0'),
  ('side_cameras_gate', 'BOTH'),
  ('side_left_rtsp_url', ''),
  ('side_right_rtsp_url', ''),
  ('dual_camera_fusion_window_seconds', '8'),
  ('dual_camera_auto_correct', '1'),
  ('kiosk_mode', 'EXIT_LANE'),
  ('pos_provider_mode', 'MOCK_POS'),
  ('pos_endpoint_or_port', '127.0.0.1:9100'),
  ('pos_timeout_seconds', '60'),
  ('kiosk_webhook_secret', ''),
  ('portal_enabled', 'true'),
  ('portal_require_otp', 'true'),
  ('portal_virtual_pos_mode', 'MOCK_POS'),
  ('portal_webhook_secret', ''),
  ('portal_vpos_api_key', ''),
  ('portal_vpos_endpoint', ''),
  ('contract_company_address', ''),
  ('contract_company_phone', ''),
  ('active_edition', 'COMMERCIAL'),
  ('feature_paid_tariffs', 'true'),
  ('feature_kiosk', 'true'),
  ('feature_pool_quotas', 'true'),
  ('feature_guest_passes', 'true'),
  ('feature_valet', 'false'),
  ('feature_wash', 'true');
