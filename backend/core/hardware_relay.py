"""Bariyer röle kontrolü: USB Serial (pyserial), TCP/IP, Modbus TCP (Waveshare) ve MOCK simülatör.

Desteklenen modlar (`system_settings.relay_mode`):
* `MOCK`       : donanımsız test simülatörü
* `SERIAL`     : USB / COM port (`entry_relay_port` / `exit_relay_port`)
* `TCP`        : ham TCP hex (`IP:PORT`)
* `MODBUS_TCP` : Waveshare 8 Kanallı Ethernet Röle Modülü (B) (Port 502)
                 - Donanımsal Flash-On (FC 0x05, adres 0x0200+ch, 100 ms adımlarla otomatik bırakma)
                 - 8 izoleli Dijital Giriş (DI1..DI8, FC 0x02): loop dedektörü, fiziksel buton, kol sensörü
"""
from __future__ import annotations

import logging
import socket
import struct
import threading
import time
from datetime import datetime
from typing import Any, Callable

from core.settings_store import SettingsStore

log = logging.getLogger("smartpark.relay")

try:
    import serial  # type: ignore
    from serial.tools import list_ports  # type: ignore
except ImportError:  # pragma: no cover
    serial = None
    list_ports = None


class RelayError(Exception):
    pass


def _hex_to_bytes(value: str) -> bytes:
    cleaned = (value or "").replace(" ", "").replace("0x", "").replace(",", "")
    try:
        return bytes.fromhex(cleaned)
    except ValueError as exc:
        raise RelayError(f"Geçersiz HEX röle komutu: {value!r}") from exc


def _recv_exact(sock: socket.socket, length: int) -> bytes:
    chunks = bytearray()
    while len(chunks) < length:
        data = sock.recv(length - len(chunks))
        if not data:
            raise RelayError("Modbus bağlantısı karşı tarafça kapatıldı.")
        chunks.extend(data)
    return bytes(chunks)


def _modbus_exchange(host: str, port: int, unit_id: int, pdu: bytes, tx_id: int, timeout: float = 2.0) -> bytes:
    if not (host or "").strip():
        raise RelayError("Modbus TCP IP adresi boş.")
    if not (1 <= port <= 65535):
        raise RelayError(f"Geçersiz Modbus portu: {port}")
    mbap = struct.pack(">HHHB", tx_id & 0xFFFF, 0, 1 + len(pdu), unit_id & 0xFF)
    try:
        with socket.create_connection((host.strip(), port), timeout=timeout) as sock:
            sock.settimeout(timeout)
            sock.sendall(mbap + pdu)
            hdr = _recv_exact(sock, 7)
            resp_tx, _proto, resp_len, _uid = struct.unpack(">HHHB", hdr)
            if resp_tx != (tx_id & 0xFFFF):
                raise RelayError(f"Modbus işlem kimliği uyuşmuyor ({resp_tx} != {tx_id & 0xFFFF}).")
            if resp_len < 2:
                raise RelayError("Geçersiz Modbus yanıt uzunluğu.")
            resp_pdu = _recv_exact(sock, resp_len - 1)
    except (OSError, ValueError) as exc:
        raise RelayError(f"Modbus TCP hatası ({host}:{port}): {exc}") from exc

    if resp_pdu[0] & 0x80:
        code = resp_pdu[1] if len(resp_pdu) > 1 else 0
        raise RelayError(f"Modbus hata kodu: 0x{code:02X}")
    return resp_pdu


def _modbus_flash_on(host: str, port: int, unit_id: int, channel: int, duration_ms: int, tx_id: int,
                     timeout: float = 2.0) -> int:
    if not (1 <= channel <= 8):
        raise RelayError(f"Röle kanalı 1-8 arasında olmalı, gelen: {channel}")
    ticks = max(1, min(0xFFFF, round(max(50, duration_ms) / 100.0)))
    addr = 0x0200 + (channel - 1)
    pdu = struct.pack(">BHH", 0x05, addr, ticks)
    last_exc: RelayError | None = None
    for attempt in range(2):
        try:
            resp = _modbus_exchange(host, port, unit_id, pdu, tx_id + attempt, timeout=timeout)
            if len(resp) < 5 or resp[0] != 0x05:
                raise RelayError("Modbus Flash-On yanıtı doğrulanamadı.")
            return ticks
        except RelayError as exc:
            last_exc = exc
            if attempt == 0:
                time.sleep(0.08)
    assert last_exc is not None
    raise last_exc


def _modbus_read_bits(host: str, port: int, unit_id: int, fc: int, count: int, tx_id: int,
                      timeout: float = 1.5) -> list[bool]:
    pdu = struct.pack(">BHH", fc, 0x0000, count)
    resp = _modbus_exchange(host, port, unit_id, pdu, tx_id, timeout=timeout)
    if len(resp) < 3 or resp[0] != fc:
        raise RelayError(f"Modbus bit okuma yanıtı geçersiz (fc=0x{fc:02X}).")
    byte_count = resp[1]
    data = resp[2 : 2 + byte_count]
    bits: list[bool] = []
    for i in range(count):
        byte_idx = i // 8
        bit_val = bool(data[byte_idx] & (1 << (i % 8))) if byte_idx < len(data) else False
        bits.append(bit_val)
    return bits


class RelayController:
    def __init__(self, settings: SettingsStore) -> None:
        self.settings = settings
        self._locks = {"ENTRY": threading.Lock(), "EXIT": threading.Lock()}
        self._modbus_lock = threading.Lock()
        self._io_lock = threading.Lock()
        self._tx_counter = 0
        self._monitor_stop = threading.Event()
        self._monitor_wake = threading.Event()
        self._monitor_thread: threading.Thread | None = None
        self._connected = False
        self._poll_count = 0
        self._relays: list[bool] = [False] * 8
        self._inputs: list[bool] = [False] * 8
        self._last_poll_at: str | None = None
        self._last_error = ""
        self.mock_state: dict[str, dict] = {
            "ENTRY": {"state": "LOW", "last_pulse": None, "count": 0},
            "EXIT": {"state": "LOW", "last_pulse": None, "count": 0},
        }

    @staticmethod
    def available_ports() -> list[dict]:
        if list_ports is None:
            return []
        return [{"device": p.device, "description": p.description} for p in list_ports.comports()]

    def _next_tx(self, step: int = 1) -> int:
        # Caller must hold self._modbus_lock or only read under lock
        self._tx_counter = (self._tx_counter + step) & 0xFFFF
        if self._tx_counter == 0:
            self._tx_counter = 1
        return self._tx_counter

    def _port_for(self, gate: str) -> str:
        return self.settings.get("entry_relay_port" if gate == "ENTRY" else "exit_relay_port")

    def _modbus_params(
        self, host: str | None = None, port: int | None = None, unit_id: int | None = None
    ) -> tuple[str, int, int]:
        h = (host if host is not None else self.settings.get("relay_modbus_host", "192.168.1.200")).strip()
        p = int(port if port is not None else self.settings.get_int("relay_modbus_port", 502))
        u = int(unit_id if unit_id is not None else self.settings.get_int("relay_modbus_unit_id", 1))
        return h, p, max(1, min(247, u))

    def _channel_for(self, gate: str) -> int:
        key = "entry_relay_channel" if gate == "ENTRY" else "exit_relay_channel"
        default = 1 if gate == "ENTRY" else 2
        ch = self.settings.get_int(key, default)
        return ch if 1 <= ch <= 8 else default

    def _apply_di_polarity(self, raw_inputs: list[bool]) -> list[bool]:
        invert = self.settings.get("relay_di_invert", "0") == "1"
        return [not v for v in raw_inputs] if invert else list(raw_inputs)

    def pulse(self, gate: str) -> dict:
        gate = gate.upper()
        if gate not in self._locks:
            raise RelayError(f"Bilinmeyen kapı: {gate}")
        mode = self.settings.get("relay_mode", "MOCK").upper()
        port = self._port_for(gate)
        duration_ms = max(50, self.settings.get_int("relay_pulse_ms", 500))
        started = datetime.now()
        extra: dict[str, Any] = {}
        with self._locks[gate]:
            if mode == "SERIAL":
                self._pulse_serial(port, duration_ms)
            elif mode == "TCP":
                self._pulse_tcp(port, duration_ms)
            elif mode == "MODBUS_TCP":
                host, mb_port, unit_id = self._modbus_params()
                ch = self._channel_for(gate)
                actual_ms = self._pulse_modbus(host, mb_port, unit_id, ch, duration_ms)
                port = f"{host}:{mb_port}#CH{ch}"
                duration_ms = actual_ms
                extra = {"channel": ch, "host": host, "modbus_port": mb_port, "unit_id": unit_id}
            else:
                mode = "MOCK"
                self._pulse_mock(gate, duration_ms)
        log.info("Röle darbesi gönderildi: kapı=%s mod=%s port=%s süre=%dms", gate, mode, port, duration_ms)
        return {
            "gate": gate,
            "mode": mode,
            "port": port,
            "pulse_ms": duration_ms,
            "at": started.isoformat(),
            **extra,
        }

    def pulse_channel(
        self,
        channel: int,
        host: str | None = None,
        port: int | None = None,
        unit_id: int | None = None,
        duration_ms: int | None = None,
    ) -> dict:
        if not (1 <= channel <= 8):
            raise RelayError(f"Röle kanalı 1-8 arasında olmalı, gelen: {channel}")
        dur = max(50, int(duration_ms if duration_ms is not None else self.settings.get_int("relay_pulse_ms", 500)))
        mb_host, mb_port, mb_uid = self._modbus_params(host, port, unit_id)
        started = datetime.now()
        actual_ms = self._pulse_modbus(mb_host, mb_port, mb_uid, channel, dur)
        log.info(
            "Modbus kanal darbesi gönderildi: CH%d (%s:%d, süre=%dms)",
            channel,
            mb_host,
            mb_port,
            actual_ms,
        )
        return {
            "ok": True,
            "mode": "MODBUS_TCP",
            "channel": channel,
            "host": mb_host,
            "port": mb_port,
            "unit_id": mb_uid,
            "pulse_ms": actual_ms,
            "at": started.isoformat(),
        }

    def _pulse_modbus(self, host: str, port: int, unit_id: int, channel: int, duration_ms: int) -> int:
        with self._modbus_lock:
            tx = self._next_tx(2)
            ticks = _modbus_flash_on(host, port, unit_id, channel, duration_ms, tx_id=tx, timeout=2.0)
        with self._io_lock:
            self._connected = True
            self._last_error = ""
            self._relays[channel - 1] = True
            self._last_poll_at = datetime.now().isoformat(timespec="seconds")
        return ticks * 100

    def probe_modbus(
        self,
        host: str | None = None,
        port: int | None = None,
        unit_id: int | None = None,
        update_cache: bool = True,
    ) -> dict:
        mb_host, mb_port, mb_uid = self._modbus_params(host, port, unit_id)
        t0 = time.perf_counter()
        try:
            with self._modbus_lock:
                tx1 = self._next_tx()
                relays = _modbus_read_bits(mb_host, mb_port, mb_uid, fc=0x01, count=8, tx_id=tx1, timeout=1.5)
                tx2 = self._next_tx()
                raw_inputs = _modbus_read_bits(mb_host, mb_port, mb_uid, fc=0x02, count=8, tx_id=tx2, timeout=1.5)
            inputs = self._apply_di_polarity(raw_inputs)
            latency_ms = round((time.perf_counter() - t0) * 1000.0, 1)
            now_iso = datetime.now().isoformat(timespec="seconds")
            if update_cache:
                with self._io_lock:
                    self._connected = True
                    self._poll_count += 1
                    self._relays = relays
                    self._inputs = inputs
                    self._last_poll_at = now_iso
                    self._last_error = ""
            return {
                "ok": True,
                "host": mb_host,
                "port": mb_port,
                "unit_id": mb_uid,
                "relays": relays,
                "inputs": inputs,
                "latency_ms": latency_ms,
                "at": now_iso,
            }
        except RelayError as exc:
            err = str(exc)
            now_iso = datetime.now().isoformat(timespec="seconds")
            if update_cache:
                with self._io_lock:
                    self._connected = False
                    self._last_error = err
                    self._last_poll_at = now_iso
            return {
                "ok": False,
                "host": mb_host,
                "port": mb_port,
                "unit_id": mb_uid,
                "error": err,
                "at": now_iso,
            }

    def io_status(self) -> dict:
        host, port, unit_id = self._modbus_params()
        mode = self.settings.get("relay_mode", "MOCK").upper()
        with self._io_lock:
            return {
                "mode": mode,
                "connected": self._connected if mode == "MODBUS_TCP" else False,
                "poll_count": self._poll_count if mode == "MODBUS_TCP" else 0,
                "host": host,
                "port": port,
                "unit_id": unit_id,
                "entry_channel": self._channel_for("ENTRY"),
                "exit_channel": self._channel_for("EXIT"),
                "relays": list(self._relays),
                "inputs": list(self._inputs),
                "di_enabled": self.settings.get("relay_di_enabled", "1") == "1",
                "di_invert": self.settings.get("relay_di_invert", "0") == "1",
                "di_require_loop_for_lpr": self.settings.get("di_require_loop_for_lpr", "0") == "1",
                "di_channels": {
                    "entry_loop": self.settings.get_int("di_entry_loop_channel", 1),
                    "exit_loop": self.settings.get_int("di_exit_loop_channel", 2),
                    "entry_button": self.settings.get_int("di_entry_button_channel", 3),
                    "exit_button": self.settings.get_int("di_exit_button_channel", 4),
                    "entry_barrier_sensor": self.settings.get_int("di_entry_barrier_sensor_channel", 5),
                    "exit_barrier_sensor": self.settings.get_int("di_exit_barrier_sensor_channel", 6),
                },
                "last_poll_at": self._last_poll_at,
                "last_error": self._last_error,
            }

    def is_loop_active(self, gate: str) -> bool | None:
        """Loop sensörü aktifse True, araç yoksa False; devre dışı veya kart çevrimdışıysa None döner."""
        if self.settings.get("relay_mode", "MOCK").upper() != "MODBUS_TCP":
            return None
        if self.settings.get("relay_di_enabled", "1") != "1":
            return None
        key = "di_entry_loop_channel" if gate.upper() == "ENTRY" else "di_exit_loop_channel"
        ch = self.settings.get_int(key, 1 if gate.upper() == "ENTRY" else 2)
        if not (1 <= ch <= 8):
            return None
        with self._io_lock:
            if not self._connected:
                return None  # Kart çevrimdışıysa fail-safe: kamerayı engelleme
            return bool(self._inputs[ch - 1])

    def wake_monitor(self) -> None:
        self._monitor_wake.set()

    def _wait_or_wake(self, timeout: float) -> None:
        self._monitor_wake.wait(timeout)
        self._monitor_wake.clear()

    def start_io_monitor(
        self,
        on_status_change: Callable[[dict[str, Any]], None] | None = None,
        on_di_rising_edge: Callable[[int], None] | None = None,
    ) -> None:
        if self._monitor_thread is not None and self._monitor_thread.is_alive():
            return
        self._monitor_stop.clear()
        self._monitor_wake.clear()

        def _loop() -> None:
            prev_inputs: list[bool] | None = None
            prev_sig: tuple[bool, tuple[bool, ...], tuple[bool, ...]] | None = None
            last_edge_at: dict[int, float] = {}
            offline_logged = False

            while not self._monitor_stop.is_set():
                mode = self.settings.get("relay_mode", "MOCK").upper()
                di_on = self.settings.get("relay_di_enabled", "1") == "1"
                host = self.settings.get("relay_modbus_host", "").strip()
                if mode != "MODBUS_TCP" or not di_on or not host:
                    prev_inputs = None
                    with self._io_lock:
                        was_conn = self._connected
                        self._connected = False
                        self._poll_count = 0
                        self._last_error = ""
                    if was_conn and on_status_change:
                        on_status_change(self.io_status())
                    prev_sig = None
                    self._wait_or_wake(1.0)
                    continue

                res = self.probe_modbus(update_cache=True)
                if not res.get("ok"):
                    prev_inputs = None
                    if not offline_logged:
                        log.warning("Modbus DI izleme çevrimdışı (%s): %s", res.get("host"), res.get("error"))
                        offline_logged = True
                    sig = (False, tuple(self._relays), tuple(self._inputs))
                    if sig != prev_sig and on_status_change:
                        on_status_change(self.io_status())
                        prev_sig = sig
                    self._wait_or_wake(3.0)
                    continue

                if offline_logged:
                    log.info("Modbus DI izleme tekrar bağlandı (%s:%s)", res.get("host"), res.get("port"))
                    offline_logged = False

                cur_inputs = list(res["inputs"])
                cur_relays = list(res["relays"])
                if prev_inputs is not None and on_di_rising_edge is not None:
                    now_m = time.monotonic()
                    for idx in range(8):
                        if not prev_inputs[idx] and cur_inputs[idx]:
                            if now_m - last_edge_at.get(idx + 1, 0.0) >= 1.5:
                                last_edge_at[idx + 1] = now_m
                                try:
                                    on_di_rising_edge(idx + 1)
                                except Exception as exc:  # noqa: BLE001
                                    log.exception("DI%d tetik işleme hatası: %s", idx + 1, exc)
                prev_inputs = cur_inputs

                sig = (True, tuple(cur_relays), tuple(cur_inputs))
                if sig != prev_sig and on_status_change:
                    on_status_change(self.io_status())
                    prev_sig = sig

                self._wait_or_wake(0.30)

        self._monitor_thread = threading.Thread(target=_loop, name="relay-io-monitor", daemon=True)
        self._monitor_thread.start()

    def stop_io_monitor(self) -> None:
        self._monitor_stop.set()
        self._monitor_wake.set()
        if self._monitor_thread is not None:
            self._monitor_thread.join(timeout=2.0)
            self._monitor_thread = None

    # ------------------------------------------------------------------ MOCK
    def _pulse_mock(self, gate: str, duration_ms: int) -> None:
        st = self.mock_state[gate]
        st["state"] = "HIGH"
        st["last_pulse"] = datetime.now().isoformat()
        st["count"] += 1
        log.info("[MOCK RÖLE] %s -> HIGH", gate)
        time.sleep(duration_ms / 1000.0)
        st["state"] = "LOW"
        log.info("[MOCK RÖLE] %s -> LOW", gate)

    # ---------------------------------------------------------------- SERIAL
    def _pulse_serial(self, port: str, duration_ms: int) -> None:
        if serial is None:
            raise RelayError("pyserial kurulu değil (pip install pyserial).")
        if not port:
            raise RelayError("Seri röle portu tanımlı değil.")
        on_cmd = self.settings.get("relay_on_hex", "A00101A2").strip().upper()
        off_cmd = self.settings.get("relay_off_hex", "A00100A1").strip().upper()
        baud = self.settings.get_int("relay_baudrate", 9600)
        try:
            with serial.Serial(port=port, baudrate=baud, timeout=1, write_timeout=1) as ser:
                if on_cmd in ("DTR", "RTS"):
                    setter = ser.setDTR if on_cmd == "DTR" else ser.setRTS
                    setter(True)
                    time.sleep(duration_ms / 1000.0)
                    setter(False)
                else:
                    ser.write(_hex_to_bytes(on_cmd))
                    ser.flush()
                    time.sleep(duration_ms / 1000.0)
                    ser.write(_hex_to_bytes(off_cmd))
                    ser.flush()
        except serial.SerialException as exc:
            raise RelayError(f"Seri port hatası ({port}): {exc}") from exc

    # ------------------------------------------------------------------- TCP
    def _pulse_tcp(self, address: str, duration_ms: int) -> None:
        if ":" not in (address or ""):
            raise RelayError(f"TCP röle adresi 'IP:PORT' biçiminde olmalı, gelen: {address!r}")
        host, port_str = address.rsplit(":", 1)
        on_cmd = _hex_to_bytes(self.settings.get("relay_on_hex", "A00101A2"))
        off_cmd = _hex_to_bytes(self.settings.get("relay_off_hex", "A00100A1"))
        try:
            with socket.create_connection((host.strip(), int(port_str)), timeout=2) as sock:
                sock.sendall(on_cmd)
                time.sleep(duration_ms / 1000.0)
                sock.sendall(off_cmd)
        except (OSError, ValueError) as exc:
            raise RelayError(f"TCP röle hatası ({address}): {exc}") from exc
