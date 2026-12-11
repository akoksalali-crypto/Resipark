"""Veritabanı bağlantı havuzu, tablo tanımları ve otomatik kurulum/migrasyon/seed.

Tablolar SQLAlchemy Core ile tanımlanır; uygulama açılışında veritabanı ve tablolar
yoksa otomatik oluşturulur, mevcut tablolardaki eksik kolonlar güvenli biçimde eklenir.
"""
from __future__ import annotations

import atexit
import logging
import os
import shutil
import sqlite3
import threading
import time as pytime
from datetime import datetime, time
from decimal import Decimal
from pathlib import Path

from sqlalchemy import (
    BigInteger,
    Boolean,
    Column,
    Date,
    DateTime,
    Enum,
    Float,
    ForeignKey,
    Index,
    Integer,
    MetaData,
    Numeric,
    String,
    Table,
    Text,
    Time,
    create_engine,
    event,
    false,
    func,
    insert,
    inspect,
    select,
    text,
    true,
)
from sqlalchemy.engine import Engine, make_url
from sqlalchemy.pool import NullPool

import config

log = logging.getLogger("smartpark.db")

metadata = MetaData()

PK_BIGINT = BigInteger().with_variant(Integer, "sqlite")
TABLE_KW = {"mysql_engine": "InnoDB", "mysql_charset": "utf8mb4"}

PAYMENT_METHODS = ("CASH", "POS", "FREE_GRACE", "SUBSCRIBER", "MANUAL_EXEMPT", "GUEST_PASS")
EDITIONS = ("RESIDENCE",)
GROUP_TYPES = ("RESIDENCE_UNIT", "CORPORATE")
OVERFLOW_POLICIES = ("HOURLY_TARIFF", "BLOCK_ENTRY")
GUEST_PASS_TYPES = ("FREE_WINDOW", "DISCOUNT_MINUTES", "SINGLE_EXIT")
VALET_STATUSES = ("PARKED", "REQUESTED", "PREPARING", "READY", "DELIVERED")
SESSION_STATUSES = ("ACTIVE", "COMPLETED", "CANCELLED")
GATES = ("ENTRY", "EXIT")
TRIGGER_SOURCES = ("AUTO_LPR", "AUTO_GRACE", "AUTO_SUBSCRIBER", "OPERATOR_PAID", "MANUAL_OVERRIDE")

PLATE_TYPES = ("PRIMARY", "SUBSTITUTE", "SECONDARY")
SPECIAL_LIST_TYPES = ("BLACKLIST", "WHITELIST")
DISCOUNT_TYPES = ("NONE", "QUOTA_FREE", "SUBSCRIBER_RATE", "MANUAL")
SERVICE_PAY_STATUSES = ("UNPAID_AT_EXIT", "PAID_AT_STATION", "WAIVED", "PAID_AT_EXIT")
WORK_STATUSES = ("PENDING", "IN_PROGRESS", "READY", "DELIVERED")
SMS_CATEGORIES = ("EMERGENCY", "REMINDER", "CUSTOM")
SMS_CHANNELS = (
    "MOCK",
    "NETGSM",
    "ILETIMERKEZI",
    "GSM_MODEM",
    "WHATSAPP_MOCK",
    "WHATSAPP_CLOUD",
    "WHATSAPP_GATEWAY",
)
NOTIFY_PREF_CHANNELS = ("SMS", "WHATSAPP", "BOTH")
WA_PROVIDERS = ("NONE", "MOCK", "META_CLOUD", "HTTP_GATEWAY")
SMS_STATUSES = ("SENT", "FAILED")
SHIFT_STATUSES = ("OPEN", "CLOSED")
PROFILE_CODES = ("DAY", "NIGHT")
KIOSK_MODES = ("EXIT_LANE", "PAY_ON_FOOT")
POS_PROVIDER_MODES = ("MOCK_POS", "GMP3_SERIAL", "TSM_REST")
POS_TX_STATUSES = ("WAITING_FOR_CARD", "APPROVED", "DECLINED", "TIMEOUT", "CANCELLED")

parking_sessions = Table(
    "parking_sessions",
    metadata,
    Column("id", PK_BIGINT, primary_key=True, autoincrement=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("raw_ocr_text", String(30)),
    Column("confidence", Float),
    Column("entry_time", DateTime, nullable=False, index=True),
    Column("exit_time", DateTime, nullable=True),
    Column("duration_minutes", Integer, nullable=False, server_default=text("0")),
    Column("day_minutes", Integer, nullable=False, server_default=text("0")),
    Column("night_minutes", Integer, nullable=False, server_default=text("0")),
    Column("day_fee", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("night_fee", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("calculated_fee", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("service_fee", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("paid_amount", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("paid_at", DateTime, nullable=True),
    Column("payment_status", String(20), nullable=False, server_default="UNPAID", index=True),
    Column("locked_by_kiosk", String(50), nullable=True),
    Column("lock_expires_at", DateTime, nullable=True),
    Column("exit_deadline", DateTime, nullable=True),
    Column("pos_tx_id", String(64), nullable=True),
    Column("tax_id", String(11), nullable=True),
    Column("payment_method", String(24), nullable=True),
    Column("payment_source", String(24), nullable=True, index=True),
    Column("prepay_amount", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("prepay_method", String(20), nullable=True),
    Column("prepay_source", String(24), nullable=True),
    Column("collector_label", String(60), nullable=True),
    Column("entry_image_path", String(255)),
    Column("exit_image_path", String(255), nullable=True),
    Column("entry_rear_image_path", String(255), nullable=True),
    Column("exit_rear_image_path", String(255), nullable=True),
    Column("entry_left_image_path", String(255), nullable=True),
    Column("entry_right_image_path", String(255), nullable=True),
    Column("exit_left_image_path", String(255), nullable=True),
    Column("exit_right_image_path", String(255), nullable=True),
    Column("entry_rear_plate", String(20), nullable=True),
    Column("exit_rear_plate", String(20), nullable=True),
    Column("dual_verified", Boolean, nullable=False, server_default=false()),
    Column("subscriber_id", Integer, nullable=True, index=True),
    Column("shift_id", PK_BIGINT, nullable=True, index=True),
    Column("key_slot", String(30), nullable=True),
    Column("visit_group_id", Integer, nullable=True, index=True),
    Column("visit_unit_label", String(120), nullable=True),
    Column("is_foreign_plate", Boolean, nullable=False, server_default=false()),
    Column("country_code", String(8), nullable=False, server_default=text("'TR'")),
    Column(
        "status",
        Enum(*SESSION_STATUSES, name="session_status"),
        nullable=False,
        server_default=text("'ACTIVE'"),
        index=True,
    ),
    **TABLE_KW,
)

tariffs = Table(
    "tariffs",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("name", String(50), nullable=False),
    Column("min_minutes", Integer, nullable=False),
    Column("max_minutes", Integer, nullable=False),
    Column("price", Numeric(10, 2), nullable=False),
    Column("is_daily_cap", Boolean, nullable=False, server_default=false()),
    **TABLE_KW,
)

tariff_profiles = Table(
    "tariff_profiles",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("code", Enum(*PROFILE_CODES, name="tariff_profile_code"), nullable=False, unique=True),
    Column("name", String(50), nullable=False),
    Column("start_time", Time, nullable=False),
    Column("end_time", Time, nullable=False),
    Column("is_flat_rate", Boolean, nullable=False, server_default=false()),
    Column("flat_price", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("daily_cap_price", Numeric(10, 2), nullable=False, server_default="0.00"),
    **TABLE_KW,
)

tariff_tiers = Table(
    "tariff_tiers",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("profile_id", Integer, ForeignKey("tariff_profiles.id", ondelete="CASCADE"), nullable=False, index=True),
    Column("min_minutes", Integer, nullable=False),
    Column("max_minutes", Integer, nullable=False),
    Column("price", Numeric(10, 2), nullable=False),
    **TABLE_KW,
)

subscribers = Table(
    "subscribers",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("plate_number", String(20), nullable=False, unique=True, index=True),
    Column("owner_name", String(100)),
    Column("phone", String(20)),
    Column("start_date", Date, nullable=False),
    Column("end_date", Date, nullable=False),
    Column("is_indefinite", Boolean, nullable=False, server_default=false()),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("max_concurrent_vehicles", Integer, nullable=False, server_default="1"),
    Column("sms_allowed", Boolean, nullable=False, server_default=true()),
    Column("preferred_notify_channel", String(16), nullable=False, server_default="SMS"),
    Column("tax_id", String(11), nullable=True),
    Column("contract_fee", Numeric(10, 2), nullable=True),
    Column("group_id", Integer, nullable=True, index=True),
    **TABLE_KW,
)

subscriber_plates = Table(
    "subscriber_plates",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("subscriber_id", Integer, nullable=False, index=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("plate_type", Enum(*PLATE_TYPES, name="plate_type"), nullable=False, server_default="SUBSTITUTE"),
    Column("valid_from", Date, nullable=True),
    Column("valid_until", Date, nullable=True),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("notes", String(200), nullable=True),
    **TABLE_KW,
)

special_plates = Table(
    "special_plates",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("plate_number", String(20), nullable=False, unique=True, index=True),
    Column("list_type", Enum(*SPECIAL_LIST_TYPES, name="special_list_type"), nullable=False),
    Column("reason", String(200), nullable=True),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("created_at", DateTime, nullable=False),
    **TABLE_KW,
)

service_catalog = Table(
    "service_catalog",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("name", String(80), nullable=False),
    Column("category", String(30), nullable=False, server_default="WASH"),
    Column("guest_price", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("subscriber_price", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    **TABLE_KW,
)

subscriber_entitlements = Table(
    "subscriber_entitlements",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("subscriber_id", Integer, nullable=False, index=True),
    Column("service_id", Integer, nullable=False, index=True),
    Column("monthly_quota", Integer, nullable=False, server_default="0"),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    **TABLE_KW,
)

service_orders = Table(
    "service_orders",
    metadata,
    Column("id", PK_BIGINT, primary_key=True, autoincrement=True),
    Column("session_id", PK_BIGINT, nullable=True, index=True),
    Column("subscriber_id", Integer, nullable=True, index=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("service_id", Integer, nullable=False),
    Column("service_name", String(80), nullable=False),
    Column("unit_price", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("discount_type", Enum(*DISCOUNT_TYPES, name="discount_type"), nullable=False, server_default="NONE"),
    Column("amount_due", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column(
        "payment_status",
        Enum(*SERVICE_PAY_STATUSES, name="service_pay_status"),
        nullable=False,
        server_default="UNPAID_AT_EXIT",
    ),
    Column("work_status", Enum(*WORK_STATUSES, name="work_status"), nullable=False, server_default="PENDING"),
    Column("customer_phone", String(25), nullable=True),
    Column("notify_sms", Boolean, nullable=False, server_default=true()),
    Column("notify_channel", String(16), nullable=False, server_default="SMS"),
    Column("sms_sent", Boolean, nullable=False, server_default=false()),
    Column("sms_sent_at", DateTime, nullable=True),
    Column("sms_status", String(20), nullable=True),
    Column("sms_error", String(255), nullable=True),
    Column("notes", String(200), nullable=True),
    Column("created_at", DateTime, nullable=False, index=True),
    Column("completed_at", DateTime, nullable=True),
    **TABLE_KW,
)

payment_transactions = Table(
    "payment_transactions",
    metadata,
    Column("tx_id", String(64), primary_key=True),
    Column("session_id", PK_BIGINT, ForeignKey("parking_sessions.id"), nullable=False, index=True),
    Column("kiosk_id", String(50), nullable=False),
    Column("kiosk_mode", String(20), nullable=False, server_default="EXIT_LANE"),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("amount", Numeric(10, 2), nullable=False),
    Column("status", String(24), nullable=False, server_default="WAITING_FOR_CARD", index=True),
    Column("provider_mode", String(24), nullable=False, server_default="MOCK_POS"),
    Column("approval_code", String(32), nullable=True),
    Column("receipt_no", String(32), nullable=True),
    Column("tax_id", String(11), nullable=True),
    Column("raw_response", Text, nullable=True),
    Column("created_at", DateTime, nullable=False, index=True),
    Column("updated_at", DateTime, nullable=False),
    **TABLE_KW,
)

subscription_plans = Table(
    "subscription_plans",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("name", String(80), nullable=False),
    Column("duration_days", Integer, nullable=False),
    Column("price", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("wash_quota_included", Integer, nullable=False, server_default="0"),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("sort_order", Integer, nullable=False, server_default="0"),
    **TABLE_KW,
)

subscription_renewals = Table(
    "subscription_renewals",
    metadata,
    Column("tx_id", String(64), primary_key=True),
    Column("subscriber_id", Integer, nullable=False, index=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("plan_id", Integer, nullable=False),
    Column("duration_days", Integer, nullable=False),
    Column("amount", Numeric(10, 2), nullable=False),
    Column("previous_end_date", Date, nullable=False),
    Column("new_end_date", Date, nullable=False),
    Column("status", String(24), nullable=False, server_default="PENDING", index=True),
    Column("provider_mode", String(24), nullable=False, server_default="MOCK_POS"),
    Column("approval_code", String(32), nullable=True),
    Column("tax_id", String(11), nullable=True),
    Column("shift_id", PK_BIGINT, nullable=True, index=True),
    Column("created_at", DateTime, nullable=False, index=True),
    Column("updated_at", DateTime, nullable=False),
    **TABLE_KW,
)

portal_otp_sessions = Table(
    "portal_otp_sessions",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("phone_number", String(25), nullable=False),
    Column("otp_code_hash", String(128), nullable=False),
    Column("session_token", String(64), nullable=True, index=True),
    Column("attempts", Integer, nullable=False, server_default="0"),
    Column("expires_at", DateTime, nullable=False),
    Column("verified_at", DateTime, nullable=True),
    **TABLE_KW,
)

sms_logs = Table(
    "sms_logs",
    metadata,
    Column("id", PK_BIGINT, primary_key=True, autoincrement=True),
    Column("recipient_phone", String(25), nullable=False),
    Column("recipient_name", String(100), nullable=True),
    Column("plate_number", String(20), nullable=True),
    Column("category", Enum(*SMS_CATEGORIES, name="sms_category"), nullable=False, server_default="CUSTOM"),
    Column("channel", String(32), nullable=False, server_default="MOCK"),
    Column("message", String(500), nullable=False),
    Column("status", Enum(*SMS_STATUSES, name="sms_status"), nullable=False),
    Column("error", String(255), nullable=True),
    Column("created_at", DateTime, nullable=False, index=True),
    **TABLE_KW,
)

shifts = Table(
    "shifts",
    metadata,
    Column("id", PK_BIGINT, primary_key=True, autoincrement=True),
    Column("operator_name", String(80), nullable=False),
    Column("opened_at", DateTime, nullable=False),
    Column("closed_at", DateTime, nullable=True),
    Column("opening_cash", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("expected_cash", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("expected_pos", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("counted_cash", Numeric(10, 2), nullable=True),
    Column("cash_diff", Numeric(10, 2), nullable=True),
    Column("manual_opens", Integer, nullable=False, server_default="0"),
    Column("exempt_count", Integer, nullable=False, server_default="0"),
    Column("notes", String(255), nullable=True),
    Column("status", Enum(*SHIFT_STATUSES, name="shift_status"), nullable=False, server_default="OPEN", index=True),
    **TABLE_KW,
)

barrier_logs = Table(
    "barrier_logs",
    metadata,
    Column("id", PK_BIGINT, primary_key=True, autoincrement=True),
    Column("gate", Enum(*GATES, name="gate"), nullable=False),
    Column("trigger_source", Enum(*TRIGGER_SOURCES, name="trigger_source"), nullable=False),
    Column("plate_number", String(20), nullable=True),
    Column("image_path", String(255), nullable=True),
    Column("rear_image_path", String(255), nullable=True),
    Column("notes", String(255), nullable=True),
    Column("created_at", DateTime, nullable=False, index=True),
    **TABLE_KW,
)

system_settings = Table(
    "system_settings",
    metadata,
    Column("setting_key", String(50), primary_key=True),
    Column("setting_value", String(255)),
    **TABLE_KW,
)

site_blocks = Table(
    "site_blocks",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("name", String(80), nullable=False, unique=True),
    Column("block_type", String(24), nullable=False, server_default="RESIDENCE"),
    Column("default_quota", Integer, nullable=False, server_default=text("1")),
    Column("default_overflow_policy", String(24), nullable=False, server_default="BLOCK_ENTRY"),
    Column("sort_order", Integer, nullable=False, server_default=text("0")),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("created_at", DateTime, nullable=False),
    **TABLE_KW,
)

subscriber_groups = Table(
    "subscriber_groups",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("block_id", Integer, nullable=True, index=True),
    Column("unit_no", String(32), nullable=True),
    Column("name", String(120), nullable=False),
    Column("group_type", String(24), nullable=False, server_default="CORPORATE"),
    Column("max_concurrent_vehicles", Integer, nullable=False, server_default=text("1")),
    Column("overflow_policy", String(24), nullable=False, server_default="HOURLY_TARIFF"),
    Column("contact_name", String(100), nullable=True),
    Column("contact_phone", String(25), nullable=True),
    Column("tax_id", String(11), nullable=True),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("created_at", DateTime, nullable=False),
    **TABLE_KW,
)

guest_passes = Table(
    "guest_passes",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("host_name", String(100), nullable=False),
    Column("pass_type", String(24), nullable=False, server_default="FREE_WINDOW"),
    Column("discount_minutes", Integer, nullable=False, server_default=text("0")),
    Column("valid_from", DateTime, nullable=False),
    Column("valid_until", DateTime, nullable=False),
    Column("is_used", Boolean, nullable=False, server_default=false()),
    Column("receipt_no", String(120), nullable=True, index=True),
    Column("receipt_amount", Numeric(10, 2), nullable=True),
    Column("store_name", String(100), nullable=True),
    Column("rule_id", Integer, nullable=True),
    Column("waived_amount", Numeric(10, 2), nullable=True),
    Column("created_by", String(64), nullable=False),
    Column("created_at", DateTime, nullable=False),
    **TABLE_KW,
)

validation_rules = Table(
    "validation_rules",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("name", String(100), nullable=False),
    Column("min_amount", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("benefit_type", String(24), nullable=False, server_default="DISCOUNT_MINUTES"),
    Column("discount_minutes", Integer, nullable=False, server_default=text("0")),
    Column("is_active", Boolean, nullable=False, server_default=true()),
    Column("sort_order", Integer, nullable=False, server_default=text("0")),
    **TABLE_KW,
)

validation_receipts = Table(
    "validation_receipts",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("receipt_no", String(64), nullable=False, unique=True, index=True),
    Column("guest_pass_id", Integer, nullable=False, index=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("store_name", String(100), nullable=True),
    Column("amount", Numeric(10, 2), nullable=False, server_default="0.00"),
    Column("created_at", DateTime, nullable=False, index=True),
    **TABLE_KW,
)

valet_tickets = Table(
    "valet_tickets",
    metadata,
    Column("id", Integer, primary_key=True, autoincrement=True),
    Column("session_id", PK_BIGINT, nullable=False, index=True),
    Column("plate_number", String(20), nullable=False, index=True),
    Column("ticket_code", String(32), nullable=False, unique=True, index=True),
    Column("customer_phone", String(25), nullable=True),
    Column("key_hook_no", String(20), nullable=True),
    Column("parking_zone", String(40), nullable=True),
    Column("valet_staff", String(64), nullable=True),
    Column("status", String(24), nullable=False, server_default="PARKED"),
    Column("requested_at", DateTime, nullable=True),
    Column("ready_at", DateTime, nullable=True),
    Column("created_at", DateTime, nullable=False),
    **TABLE_KW,
)

Index("ix_sessions_status_plate", parking_sessions.c.status, parking_sessions.c.plate_number)

DEFAULT_TARIFFS = [
    {"name": "0-15 Dk Ücretsiz", "min_minutes": 0, "max_minutes": 15, "price": Decimal("0.00"), "is_daily_cap": False},
    {"name": "0-1 Saat", "min_minutes": 16, "max_minutes": 60, "price": Decimal("50.00"), "is_daily_cap": False},
    {"name": "1-3 Saat", "min_minutes": 61, "max_minutes": 180, "price": Decimal("90.00"), "is_daily_cap": False},
    {"name": "3-6 Saat", "min_minutes": 181, "max_minutes": 360, "price": Decimal("130.00"), "is_daily_cap": False},
    {"name": "6-12 Saat", "min_minutes": 361, "max_minutes": 720, "price": Decimal("180.00"), "is_daily_cap": False},
    {"name": "12-24 Saat (Günlük Tavan)", "min_minutes": 721, "max_minutes": 1440, "price": Decimal("250.00"), "is_daily_cap": True},
]

DEFAULT_TARIFF_PROFILES = [
    {
        "code": "DAY",
        "name": "Gündüz Tarifesi",
        "start_time": time(6, 0, 0),
        "end_time": time(20, 0, 0),
        "is_flat_rate": False,
        "flat_price": Decimal("0.00"),
        "daily_cap_price": Decimal("280.00"),
    },
    {
        "code": "NIGHT",
        "name": "Gece Tarifesi",
        "start_time": time(20, 0, 0),
        "end_time": time(6, 0, 0),
        "is_flat_rate": False,
        "flat_price": Decimal("100.00"),
        "daily_cap_price": Decimal("100.00"),
    },
]

DEFAULT_TARIFF_TIERS = {
    "DAY": [
        {"min_minutes": 0, "max_minutes": 60, "price": Decimal("80.00")},
        {"min_minutes": 61, "max_minutes": 180, "price": Decimal("140.00")},
        {"min_minutes": 181, "max_minutes": 360, "price": Decimal("200.00")},
        {"min_minutes": 361, "max_minutes": 840, "price": Decimal("280.00")},
    ],
    "NIGHT": [
        {"min_minutes": 0, "max_minutes": 60, "price": Decimal("40.00")},
        {"min_minutes": 61, "max_minutes": 180, "price": Decimal("70.00")},
        {"min_minutes": 181, "max_minutes": 600, "price": Decimal("100.00")},
    ],
}

DEFAULT_SERVICES = [
    {"name": "Dış Yıkama", "category": "WASH", "guest_price": Decimal("250.00"), "subscriber_price": Decimal("150.00"), "is_active": True},
    {"name": "İç-Dış Yıkama", "category": "WASH", "guest_price": Decimal("450.00"), "subscriber_price": Decimal("300.00"), "is_active": True},
    {"name": "Detaylı Temizlik", "category": "WASH", "guest_price": Decimal("1500.00"), "subscriber_price": Decimal("1200.00"), "is_active": True},
    {"name": "EV Şarj (Saatlik)", "category": "EV_CHARGE", "guest_price": Decimal("120.00"), "subscriber_price": Decimal("100.00"), "is_active": True},
]

DEFAULT_SUBSCRIPTION_PLANS = [
    {
        "name": "Aylık Standart Abonelik",
        "duration_days": 30,
        "price": Decimal("1500.00"),
        "wash_quota_included": 1,
        "is_active": True,
        "sort_order": 1,
    },
    {
        "name": "3 Aylık Avantajlı Paket",
        "duration_days": 90,
        "price": Decimal("4000.00"),
        "wash_quota_included": 3,
        "is_active": True,
        "sort_order": 2,
    },
    {
        "name": "Yıllık Kurumsal Abonelik",
        "duration_days": 365,
        "price": Decimal("14000.00"),
        "wash_quota_included": 12,
        "is_active": True,
        "sort_order": 3,
    },
]

DEFAULT_VALIDATION_RULES = [
    {
        "name": "500 TL+ Alışveriş — 2 Saat Ücretsiz",
        "min_amount": Decimal("500.00"),
        "benefit_type": "DISCOUNT_MINUTES",
        "discount_minutes": 120,
        "is_active": True,
        "sort_order": 1,
    },
    {
        "name": "1.000 TL+ Alışveriş — 4 Saat Ücretsiz",
        "min_amount": Decimal("1000.00"),
        "benefit_type": "DISCOUNT_MINUTES",
        "discount_minutes": 240,
        "is_active": True,
        "sort_order": 2,
    },
    {
        "name": "1.500 TL+ Alışveriş — Tam Ücretsiz Çıkış",
        "min_amount": Decimal("1500.00"),
        "benefit_type": "FREE_EXIT",
        "discount_minutes": 0,
        "is_active": True,
        "sort_order": 3,
    },
]

DEFAULT_SETTINGS = {
    "entry_rtsp_url": "MOCK_VIDEO",
    "exit_rtsp_url": "MOCK_VIDEO",
    "entry_relay_port": "COM3",
    "exit_relay_port": "COM4",
    "relay_mode": "MOCK",
    "relay_modbus_host": "192.168.1.200",
    "relay_modbus_port": "502",
    "relay_modbus_unit_id": "1",
    "entry_relay_channel": "1",
    "exit_relay_channel": "2",
    "relay_di_enabled": "1",
    "relay_di_invert": "0",
    "di_require_loop_for_lpr": "0",
    "di_entry_loop_channel": "1",
    "di_exit_loop_channel": "2",
    "di_entry_button_channel": "3",
    "di_exit_button_channel": "4",
    "di_entry_barrier_sensor_channel": "5",
    "di_exit_barrier_sensor_channel": "6",
    "cooldown_seconds": "60",
    "grace_period_minutes": "15",
    "exit_grace_after_payment_minutes": "15",
    "fuzzy_match_max_distance": "1",
    "relay_pulse_ms": "500",
    "relay_baudrate": "9600",
    "relay_on_hex": "A00101A2",
    "relay_off_hex": "A00100A1",
    "total_capacity": "200",
    "lpr_enabled": "1",
    "foreign_plate_lpr_enabled": "1",
    "entry_only_registered_plates": "1",
    "admin_pin_hash": "",
    "capture_retention_days": "60",
    "auto_backup_enabled": "1",
    "backup_dir": "",
    "sms_provider": "MOCK",
    "sms_api_user": "",
    "sms_api_password": "",
    "sms_sender_title": "RESIPARK",
    "sms_gsm_port": "",
    "sms_fallback_gsm": "0",
    "notify_default_channel": "SMS",
    "wa_provider": "NONE",
    "wa_api_url": "",
    "wa_phone_number_id": "",
    "wa_access_token": "",
    "wa_template_wash_ready": "",
    "wa_template_wash_create": "",
    "wa_template_lang": "tr",
    "wa_fallback_to_sms": "1",
    "wa_include_location_url": "",
    "wash_ready_dispatch_mode": "DEFER_TO_PC",
    "receipt_header": "SMARTPARK OTOPARK",
    "receipt_footer": "Iyi yolculuklar dileriz",
    "receipt_printer_ip": "",
    "receipt_printer_port": "9100",
    "receipt_auto_print": "0",
    "entry_rear_rtsp_url": "",
    "exit_rear_rtsp_url": "",
    "side_cameras_enabled": "0",
    "side_cameras_gate": "BOTH",
    "side_left_rtsp_url": "",
    "side_right_rtsp_url": "",
    "dual_camera_fusion_window_seconds": "8",
    "dual_camera_auto_correct": "1",
    "media_center_enabled": "0",
    "media_center_auto_mute": "1",
    "media_center_trigger_events": "EXIT_PAYMENT_REQUIRED,EXIT_FUZZY_MATCH,EXIT_NO_MATCH,BLACKLIST_ALERT",
    "media_center_action_mute": "1",
    "media_center_action_pause": "1",
    "media_center_action_minimize": "1",
    "media_center_entry_action_mute": "1",
    "media_center_entry_action_pause": "0",
    "media_center_entry_action_minimize": "0",
    "media_center_auto_restore": "0",
    "media_center_auto_resume": "0",
    "media_center_allowed_domains": "youtube.com,youtu.be,music.youtube.com,open.spotify.com,trtdinle.com",
    "lan_preferred_host": "",
    "wash_sms_enabled": "1",
    "wash_sms_template": "Sayin musterimiz, {plaka} plakali aracinizin {hizmet} islemi tamamlanmistir. Aracinizi teslim alabilirsiniz. - {otopark}",
    "wash_sms_on_create_enabled": "0",
    "wash_sms_create_template": "Sayin musterimiz, {plaka} plakali araciniz {hizmet} icin teslim alinmistir. Tamamlandiginda SMS ile bilgilendirileceksiniz. - {otopark}",
    "kiosk_mode": "EXIT_LANE",
    "pos_provider_mode": "MOCK_POS",
    "pos_endpoint_or_port": "127.0.0.1:9100",
    "pos_timeout_seconds": "60",
    "kiosk_webhook_secret": "",
    "portal_enabled": "true",
    "portal_require_otp": "true",
    "portal_virtual_pos_mode": "MOCK_POS",
    "portal_webhook_secret": "",
    "portal_vpos_api_key": "",
    "portal_vpos_endpoint": "",
    "contract_company_address": "",
    "contract_company_phone": "",
    "active_edition": "RESIDENCE",
    "feature_paid_tariffs": "false",
    "feature_kiosk": "false",
    "feature_pool_quotas": "true",
    "feature_guest_passes": "true",
    "feature_valet": "false",
    "feature_wash": "false",
}

engine: Engine | None = None


def get_engine() -> Engine:
    if engine is None:
        raise RuntimeError("Veritabanı henüz başlatılmadı (init_db çağrılmadı).")
    return engine


def _ensure_mysql_database() -> None:
    server_engine = create_engine(config.MYSQL_SERVER_URL, pool_pre_ping=True)
    try:
        with server_engine.begin() as conn:
            conn.execute(
                text(
                    f"CREATE DATABASE IF NOT EXISTS `{config.DB_NAME}` "
                    "CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci"
                )
            )
    finally:
        server_engine.dispose()


def _ensure_columns(eng: Engine) -> None:
    """Mevcut tablolara sonradan eklenen kolonları güvenli biçimde ekler (MySQL 5.7 & SQLite)."""
    insp = inspect(eng)
    is_mysql = eng.dialect.name.startswith("mysql")

    migrations: dict[str, list[tuple[str, str, str]]] = {
        "subscribers": [
            ("max_concurrent_vehicles", "INT NOT NULL DEFAULT 1", "INTEGER NOT NULL DEFAULT 1"),
            ("sms_allowed", "BOOLEAN NOT NULL DEFAULT TRUE", "BOOLEAN NOT NULL DEFAULT 1"),
        ],
        "parking_sessions": [
            ("day_minutes", "INT NOT NULL DEFAULT 0", "INTEGER NOT NULL DEFAULT 0"),
            ("night_minutes", "INT NOT NULL DEFAULT 0", "INTEGER NOT NULL DEFAULT 0"),
            ("day_fee", "DECIMAL(10,2) NOT NULL DEFAULT '0.00'", "NUMERIC(10, 2) NOT NULL DEFAULT '0.00'"),
            ("night_fee", "DECIMAL(10,2) NOT NULL DEFAULT '0.00'", "NUMERIC(10, 2) NOT NULL DEFAULT '0.00'"),
            ("service_fee", "DECIMAL(10,2) NOT NULL DEFAULT '0.00'", "NUMERIC(10, 2) NOT NULL DEFAULT '0.00'"),
            ("paid_at", "DATETIME NULL", "DATETIME NULL"),
            ("subscriber_id", "INT NULL", "INTEGER NULL"),
            ("shift_id", "BIGINT NULL", "INTEGER NULL"),
            ("key_slot", "VARCHAR(30) NULL", "VARCHAR(30) NULL"),
            ("is_foreign_plate", "BOOLEAN NOT NULL DEFAULT FALSE", "BOOLEAN NOT NULL DEFAULT 0"),
            ("country_code", "VARCHAR(8) NOT NULL DEFAULT 'TR'", "VARCHAR(8) NOT NULL DEFAULT 'TR'"),
            ("entry_rear_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("exit_rear_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("entry_left_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("entry_right_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("exit_left_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("exit_right_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("entry_rear_plate", "VARCHAR(20) NULL", "VARCHAR(20) NULL"),
            ("exit_rear_plate", "VARCHAR(20) NULL", "VARCHAR(20) NULL"),
            ("dual_verified", "BOOLEAN NOT NULL DEFAULT FALSE", "BOOLEAN NOT NULL DEFAULT 0"),
            ("payment_source", "VARCHAR(24) NULL", "VARCHAR(24) NULL"),
            ("prepay_amount", "DECIMAL(10,2) NOT NULL DEFAULT '0.00'", "NUMERIC(10, 2) NOT NULL DEFAULT '0.00'"),
            ("prepay_method", "VARCHAR(20) NULL", "VARCHAR(20) NULL"),
            ("prepay_source", "VARCHAR(24) NULL", "VARCHAR(24) NULL"),
            ("collector_label", "VARCHAR(60) NULL", "VARCHAR(60) NULL"),
            ("payment_status", "VARCHAR(20) NOT NULL DEFAULT 'UNPAID'", "VARCHAR(20) NOT NULL DEFAULT 'UNPAID'"),
            ("locked_by_kiosk", "VARCHAR(50) NULL", "VARCHAR(50) NULL"),
            ("lock_expires_at", "DATETIME NULL", "DATETIME NULL"),
            ("exit_deadline", "DATETIME NULL", "DATETIME NULL"),
            ("pos_tx_id", "VARCHAR(64) NULL", "VARCHAR(64) NULL"),
            ("tax_id", "VARCHAR(11) NULL", "VARCHAR(11) NULL"),
            ("visit_group_id", "INT NULL", "INTEGER NULL"),
            ("visit_unit_label", "VARCHAR(120) NULL", "VARCHAR(120) NULL"),
        ],
        "barrier_logs": [
            ("image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
            ("rear_image_path", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
        ],
        "service_orders": [
            ("customer_phone", "VARCHAR(25) NULL", "VARCHAR(25) NULL"),
            ("notify_sms", "BOOLEAN NOT NULL DEFAULT TRUE", "BOOLEAN NOT NULL DEFAULT 1"),
            ("notify_channel", "VARCHAR(16) NOT NULL DEFAULT 'SMS'", "VARCHAR(16) NOT NULL DEFAULT 'SMS'"),
            ("sms_sent", "BOOLEAN NOT NULL DEFAULT FALSE", "BOOLEAN NOT NULL DEFAULT 0"),
            ("sms_sent_at", "DATETIME NULL", "DATETIME NULL"),
            ("sms_status", "VARCHAR(20) NULL", "VARCHAR(20) NULL"),
            ("sms_error", "VARCHAR(255) NULL", "VARCHAR(255) NULL"),
        ],
        "subscribers": [
            ("is_indefinite", "BOOLEAN NOT NULL DEFAULT FALSE", "BOOLEAN NOT NULL DEFAULT 0"),
            ("preferred_notify_channel", "VARCHAR(16) NOT NULL DEFAULT 'SMS'", "VARCHAR(16) NOT NULL DEFAULT 'SMS'"),
            ("tax_id", "VARCHAR(11) NULL", "VARCHAR(11) NULL"),
            ("contract_fee", "DECIMAL(10,2) NULL", "NUMERIC(10, 2) NULL"),
            ("group_id", "INT NULL", "INTEGER NULL"),
        ],
        "subscription_plans": [
            ("wash_quota_included", "INT NOT NULL DEFAULT 0", "INTEGER NOT NULL DEFAULT 0"),
            ("is_active", "BOOLEAN NOT NULL DEFAULT TRUE", "BOOLEAN NOT NULL DEFAULT 1"),
            ("sort_order", "INT NOT NULL DEFAULT 0", "INTEGER NOT NULL DEFAULT 0"),
        ],
        "subscription_renewals": [
            ("provider_mode", "VARCHAR(24) NOT NULL DEFAULT 'MOCK_POS'", "VARCHAR(24) NOT NULL DEFAULT 'MOCK_POS'"),
            ("approval_code", "VARCHAR(32) NULL", "VARCHAR(32) NULL"),
            ("tax_id", "VARCHAR(11) NULL", "VARCHAR(11) NULL"),
            ("shift_id", "BIGINT NULL", "INTEGER NULL"),
        ],
        "portal_otp_sessions": [
            ("session_token", "VARCHAR(64) NULL", "VARCHAR(64) NULL"),
            ("attempts", "INT NOT NULL DEFAULT 0", "INTEGER NOT NULL DEFAULT 0"),
            ("verified_at", "DATETIME NULL", "DATETIME NULL"),
        ],
        "guest_passes": [
            ("receipt_no", "VARCHAR(120) NULL", "VARCHAR(120) NULL"),
            ("receipt_amount", "DECIMAL(10,2) NULL", "NUMERIC(10, 2) NULL"),
            ("store_name", "VARCHAR(100) NULL", "VARCHAR(100) NULL"),
            ("rule_id", "INT NULL", "INTEGER NULL"),
            ("waived_amount", "DECIMAL(10,2) NULL", "NUMERIC(10, 2) NULL"),
        ],
        "subscriber_groups": [
            ("block_id", "INT NULL", "INTEGER NULL"),
            ("unit_no", "VARCHAR(32) NULL", "VARCHAR(32) NULL"),
        ],
    }

    with eng.begin() as conn:
        for table_name, cols in migrations.items():
            if not insp.has_table(table_name):
                continue
            existing = {c["name"] for c in insp.get_columns(table_name)}
            for col_name, mysql_def, sqlite_def in cols:
                if col_name not in existing:
                    col_ddl = mysql_def if is_mysql else sqlite_def
                    conn.execute(text(f"ALTER TABLE `{table_name}` ADD COLUMN `{col_name}` {col_ddl}"))
                    log.info("Migrasyon: %s.%s kolonu eklendi.", table_name, col_name)

        # Mevcut DB'lerde sms_logs.channel eski ENUM / CHECK kısıtını VARCHAR(32)'ye geçir
        if insp.has_table("sms_logs"):
            if is_mysql:
                ch_col = next((c for c in insp.get_columns("sms_logs") if c["name"] == "channel"), None)
                if ch_col and "enum" in str(ch_col.get("type", "")).lower():
                    conn.execute(
                        text("ALTER TABLE `sms_logs` MODIFY COLUMN `channel` VARCHAR(32) NOT NULL DEFAULT 'MOCK'")
                    )
                    log.info("Migrasyon: sms_logs.channel VARCHAR(32) olarak güncellendi.")
            else:
                ddl = conn.execute(
                    text("SELECT sql FROM sqlite_master WHERE type='table' AND name='sms_logs'")
                ).scalar()
                if ddl and "CHECK" in ddl.upper() and "WHATSAPP" not in ddl.upper():
                    conn.execute(text("DROP INDEX IF EXISTS ix_sms_logs_created_at"))
                    conn.execute(text("ALTER TABLE sms_logs RENAME TO _sms_logs_old"))
                    sms_logs.create(conn)
                    conn.execute(
                        text(
                            "INSERT INTO sms_logs (id, recipient_phone, recipient_name, plate_number, "
                            "category, channel, message, status, error, created_at) "
                            "SELECT id, recipient_phone, recipient_name, plate_number, "
                            "category, channel, message, status, error, created_at FROM _sms_logs_old"
                        )
                    )
                    conn.execute(text("DROP TABLE _sms_logs_old"))
                    log.info("Migrasyon: SQLite sms_logs.channel CHECK kısıtı güncellendi.")

        # Mevcut DB'lerde parking_sessions.payment_method eski ENUM / CHECK kısıtını VARCHAR(24)'e geçir
        if insp.has_table("parking_sessions") and is_mysql:
            pm_col = next((c for c in insp.get_columns("parking_sessions") if c["name"] == "payment_method"), None)
            if pm_col and "enum" in str(pm_col.get("type", "")).lower():
                conn.execute(
                    text("ALTER TABLE `parking_sessions` MODIFY COLUMN `payment_method` VARCHAR(24) NULL")
                )
                log.info("Migrasyon: parking_sessions.payment_method VARCHAR(24) olarak güncellendi.")

        # Mevcut aboneler için PRIMARY plaka kaydını subscriber_plates'e senkronize et
        subs = conn.execute(select(subscribers.c.id, subscribers.c.plate_number, subscribers.c.is_active)).all()
        if subs:
            existing_primary = {
                r.subscriber_id
                for r in conn.execute(
                    select(subscriber_plates.c.subscriber_id).where(subscriber_plates.c.plate_type == "PRIMARY")
                )
            }
            to_insert = [
                {
                    "subscriber_id": s.id,
                    "plate_number": s.plate_number,
                    "plate_type": "PRIMARY",
                    "is_active": bool(s.is_active),
                }
                for s in subs
                if s.id not in existing_primary
            ]
            if to_insert:
                conn.execute(insert(subscriber_plates), to_insert)

    # SQLite: parking_sessions.payment_method eski CHECK kisiti kaldir (PRAGMA foreign_keys transaction disinda ayarlanir)
    if not is_mysql and insp.has_table("parking_sessions"):
        with eng.connect() as c0:
            ps_ddl = c0.execute(
                text("SELECT sql FROM sqlite_master WHERE type='table' AND name='parking_sessions'")
            ).scalar()
        if ps_ddl and "CHECK" in ps_ddl.upper():
            from sqlalchemy.schema import CreateIndex, CreateTable

            raw = eng.raw_connection()
            try:
                cur = raw.cursor()
                cur.execute("PRAGMA foreign_keys=OFF")
                cur.execute("BEGIN")
                idx_rows = cur.execute(
                    "SELECT name FROM sqlite_master WHERE type='index' AND tbl_name='parking_sessions' "
                    "AND name NOT LIKE 'sqlite_autoindex_%'"
                ).fetchall()
                for (idx_name,) in idx_rows:
                    cur.execute(f'DROP INDEX IF EXISTS "{idx_name}"')
                cur.execute("ALTER TABLE parking_sessions RENAME TO _parking_sessions_old")
                create_sql = str(CreateTable(parking_sessions).compile(eng))
                cur.execute(create_sql)
                for idx in sorted(parking_sessions.indexes, key=lambda i: i.name or ""):
                    cur.execute(str(CreateIndex(idx).compile(eng)))
                old_cols = {r[1] for r in cur.execute("PRAGMA table_info(_parking_sessions_old)").fetchall()}
                common_cols = [c.name for c in parking_sessions.columns if c.name in old_cols]
                col_list = ", ".join(f'"{c}"' for c in common_cols)
                cur.execute(f"INSERT INTO parking_sessions ({col_list}) SELECT {col_list} FROM _parking_sessions_old")
                cur.execute("DROP TABLE _parking_sessions_old")
                raw.commit()
                cur.execute("PRAGMA foreign_keys=ON")
                log.info("Migrasyon: SQLite parking_sessions.payment_method CHECK kısıtı kaldırıldı.")
            except Exception:
                raw.rollback()
                raise
            finally:
                raw.close()


def init_db() -> Engine:
    """Veritabanını/tabloları oluşturur, eksik kolonları migre eder ve seed verilerini ekler."""
    global engine
    url = config.DATABASE_URL
    if url.startswith("mysql"):
        _ensure_mysql_database()
        engine = create_engine(
            url, pool_pre_ping=True, pool_size=10, max_overflow=20, pool_recycle=3600, future=True
        )
    else:
        is_sqlite = url.startswith("sqlite")
        connect_args = {"check_same_thread": False, "timeout": 30} if is_sqlite else {}
        engine = create_engine(url, future=True, connect_args=connect_args)
        if is_sqlite:
            @event.listens_for(engine, "connect")
            def _configure_sqlite(dbapi_conn, _conn_record):
                cursor = dbapi_conn.cursor()
                try:
                    cursor.execute("PRAGMA journal_mode=WAL")
                    cursor.execute("PRAGMA synchronous=NORMAL")
                    cursor.execute("PRAGMA busy_timeout=10000")
                    cursor.execute("PRAGMA foreign_keys=ON")
                finally:
                    cursor.close()

    metadata.create_all(engine)
    _ensure_columns(engine)
    _seed_defaults(engine)
    log.info("Veritabanı hazır: %s", engine.url.render_as_string(hide_password=True))
    return engine


def _seed_defaults(eng: Engine) -> None:
    """Varsayılan tarife, paket ve sistem ayarlarını güvenli biçimde tohumlar."""
    with eng.begin() as conn:
        tariff_count = conn.execute(select(func.count()).select_from(tariffs)).scalar_one()
        if tariff_count == 0:
            conn.execute(insert(tariffs), DEFAULT_TARIFFS)
            log.info("Varsayılan tarifeler eklendi.")
        profile_count = conn.execute(select(func.count()).select_from(tariff_profiles)).scalar_one()
        if profile_count == 0:
            for prof in DEFAULT_TARIFF_PROFILES:
                res = conn.execute(insert(tariff_profiles).values(**prof))
                pid = int(res.inserted_primary_key[0])
                tiers = [
                    {"profile_id": pid, **t}
                    for t in DEFAULT_TARIFF_TIERS.get(prof["code"], [])
                ]
                if tiers:
                    conn.execute(insert(tariff_tiers), tiers)
            log.info("Varsayılan Gündüz/Gece zaman dilimi tarifeleri eklendi.")
        service_count = conn.execute(select(func.count()).select_from(service_catalog)).scalar_one()
        if service_count == 0:
            conn.execute(insert(service_catalog), DEFAULT_SERVICES)
            log.info("Varsayılan ek hizmet kataloğu eklendi.")
        plan_count = conn.execute(select(func.count()).select_from(subscription_plans)).scalar_one()
        if plan_count == 0:
            conn.execute(insert(subscription_plans), DEFAULT_SUBSCRIPTION_PLANS)
            log.info("Varsayılan abonelik yenileme paketleri eklendi.")
        val_rule_count = conn.execute(select(func.count()).select_from(validation_rules)).scalar_one()
        if val_rule_count == 0:
            conn.execute(insert(validation_rules), DEFAULT_VALIDATION_RULES)
            log.info("Varsayılan AVM alışveriş doğrulama kuralları eklendi.")
        existing = {r[0] for r in conn.execute(select(system_settings.c.setting_key))}
        missing = [
            {"setting_key": k, "setting_value": v}
            for k, v in DEFAULT_SETTINGS.items()
            if k not in existing
        ]
        if missing:
            conn.execute(insert(system_settings), missing)
            log.info("Varsayılan ayarlar eklendi: %s", ", ".join(m["setting_key"] for m in missing))

        if "app_installed_version" in existing:
            conn.execute(
                system_settings.update()
                .where(system_settings.c.setting_key == "app_installed_version")
                .values(setting_value=config.APP_VERSION)
            )
        else:
            conn.execute(
                insert(system_settings),
                {"setting_key": "app_installed_version", "setting_value": config.APP_VERSION},
            )


# ------------------------------------------------------------------ İzole Demo Modu
_demo_lock = threading.RLock()
_prod_engine: Engine | None = None
_demo_engine: Engine | None = None
_demo_db_path: Path | None = None
_demo_captures_rel: str = ""
_demo_captures_dir: Path | None = None
_demo_pid: int | None = None


def is_demo_mode() -> bool:
    with _demo_lock:
        return _demo_engine is not None and engine is _demo_engine


def demo_captures_rel_prefix() -> str:
    with _demo_lock:
        return _demo_captures_rel if is_demo_mode() else ""


def demo_captures_dir() -> Path | None:
    with _demo_lock:
        return _demo_captures_dir if is_demo_mode() else None


def get_demo_state() -> dict:
    with _demo_lock:
        active = is_demo_mode()
        return {
            "enabled": active,
            "pid": _demo_pid if active else None,
            "db_file": str(_demo_db_path) if (active and _demo_db_path) else "",
            "captures_dir": str(_demo_captures_dir) if (active and _demo_captures_dir) else "",
        }


def _delete_with_retry(target: Path, is_dir: bool = False) -> None:
    for attempt in range(7):
        if not target.exists():
            return
        try:
            if is_dir:
                shutil.rmtree(target)
            else:
                target.unlink()
            return
        except (PermissionError, OSError):
            pytime.sleep(0.08 * (attempt + 1))


def _dispose_demo_artifacts() -> None:
    global _demo_engine, _demo_db_path, _demo_captures_rel, _demo_captures_dir, _demo_pid
    eng = _demo_engine
    db_path = _demo_db_path
    cap_dir = _demo_captures_dir
    _demo_engine = None
    _demo_db_path = None
    _demo_captures_rel = ""
    _demo_captures_dir = None
    _demo_pid = None

    if eng is not None:
        try:
            eng.dispose()
        except Exception:
            pass

    if db_path is not None:
        _delete_with_retry(db_path, is_dir=False)
        for suffix in ("-wal", "-shm", "-journal"):
            _delete_with_retry(Path(str(db_path) + suffix), is_dir=False)

    if cap_dir is not None:
        _delete_with_retry(cap_dir, is_dir=True)


def _demo_base_dir() -> Path:
    try:
        u = make_url(config.DATABASE_URL)
        if u.drivername.startswith("sqlite") and u.database and u.database != ":memory:":
            return Path(u.database).resolve().parent
    except Exception:
        pass
    return config.STORAGE_DIR


def enter_demo_sandbox(copy_settings: bool = True) -> dict:
    """PID-izole geçici SQLite sandbox DB (`NullPool`) ve `_demo_<pid>` capture klasörü açar."""
    global engine, _prod_engine, _demo_engine, _demo_db_path, _demo_captures_rel, _demo_captures_dir, _demo_pid
    with _demo_lock:
        if is_demo_mode():
            return get_demo_state()

        if engine is None:
            init_db()
        _prod_engine = engine

        prod_settings: dict[str, str] = {}
        if copy_settings and _prod_engine is not None:
            try:
                with _prod_engine.connect() as conn:
                    rows = conn.execute(
                        select(system_settings.c.setting_key, system_settings.c.setting_value)
                    ).all()
                    prod_settings = {str(k): str(v) for k, v in rows}
            except Exception as exc:
                log.warning("Demo sandbox ayarları kopyalanamadı: %s", exc)

        pid = os.getpid()
        base_dir = _demo_base_dir()
        base_dir.mkdir(parents=True, exist_ok=True)
        demo_db = base_dir / f"demo_sandbox_{pid}.db"
        cap_rel = f"_demo_{pid}"
        cap_dir = config.CAPTURES_DIR / cap_rel

        _delete_with_retry(demo_db, is_dir=False)
        for suffix in ("-wal", "-shm", "-journal"):
            _delete_with_retry(Path(str(demo_db) + suffix), is_dir=False)
        _delete_with_retry(cap_dir, is_dir=True)
        cap_dir.mkdir(parents=True, exist_ok=True)

        demo_eng = create_engine(
            f"sqlite:///{demo_db.as_posix()}",
            future=True,
            poolclass=NullPool,
            connect_args={"check_same_thread": False, "timeout": 30},
        )

        @event.listens_for(demo_eng, "connect")
        def _configure_demo_sqlite(dbapi_conn, _conn_record):
            cursor = dbapi_conn.cursor()
            try:
                cursor.execute("PRAGMA journal_mode=DELETE")
                cursor.execute("PRAGMA synchronous=NORMAL")
                cursor.execute("PRAGMA busy_timeout=5000")
                cursor.execute("PRAGMA foreign_keys=ON")
            finally:
                cursor.close()

        metadata.create_all(demo_eng)
        _ensure_columns(demo_eng)
        _seed_defaults(demo_eng)

        if prod_settings:
            with demo_eng.begin() as conn:
                existing_keys = {r[0] for r in conn.execute(select(system_settings.c.setting_key))}
                for k, v in prod_settings.items():
                    if k == "app_installed_version":
                        continue
                    if k in existing_keys:
                        conn.execute(
                            system_settings.update()
                            .where(system_settings.c.setting_key == k)
                            .values(setting_value=v)
                        )
                    else:
                        conn.execute(
                            insert(system_settings),
                            {"setting_key": k, "setting_value": v},
                        )

        _demo_engine = demo_eng
        _demo_db_path = demo_db
        _demo_captures_rel = cap_rel
        _demo_captures_dir = cap_dir
        _demo_pid = pid
        engine = demo_eng
        log.warning("İzole DEMO modu başlatıldı: db=%s captures=%s", demo_db, cap_dir)
        return get_demo_state()


def exit_demo_sandbox() -> dict:
    """Demo sandbox veritabanını/fotoğraflarını temizleyip gerçek DB'ye döner."""
    global engine
    with _demo_lock:
        if not is_demo_mode():
            return get_demo_state()
        if _prod_engine is not None:
            engine = _prod_engine
        _dispose_demo_artifacts()
        log.warning("DEMO modundan çıkıldı; gerçek veritabanına dönüldü.")
        return get_demo_state()


atexit.register(_dispose_demo_artifacts)


def backup_sqlite_db(backup_dir: Path, label: str = "pre_upgrade") -> Path | None:
    """SQLite veritabanının (WAL güvenli) sıcak yedeğini alır."""
    u = make_url(config.DATABASE_URL)
    if not u.drivername.startswith("sqlite") or not u.database or u.database == ":memory:":
        return None
    src_path = Path(u.database)
    if not src_path.is_file():
        return None
    backup_dir.mkdir(parents=True, exist_ok=True)
    ts = datetime.now().strftime("%Y%m%d_%H%M%S")
    dst_path = backup_dir / f"{label}_{ts}.db"
    src_conn = sqlite3.connect(str(src_path), timeout=30)
    dst_conn = sqlite3.connect(str(dst_path))
    try:
        src_conn.backup(dst_conn)
    finally:
        dst_conn.close()
        src_conn.close()
    log.info("SQLite yedeği alındı: %s", dst_path)
    return dst_path
