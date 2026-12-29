"""
Unit tests for blocking IDS offenders (ipsblock.py) and its firewall hook.

Run with:  pytest router/test_ipsblock.py -v
"""
from unittest.mock import patch

import pytest

from test_app import flask_app
import ipsblock

ATTACKER = "192.168.90.6"
PLC = "192.168.95.2"
HMI = "192.168.90.107"


def alert(src=ATTACKER, priority=1, sid=1000):
    return {"event_type": "alert", "src_ip": src, "dest_ip": PLC,
            "alert": {"severity": priority, "signature_id": sid, "signature": "test"}}


def config(**kw):
    return {**ipsblock.normalize_config(None), "enabled": True, **kw}


@pytest.fixture
def live(tmp_path):
    """Real state files, fake iptables. Yields the list of loaded chains."""
    loaded = []
    with patch.object(ipsblock, "STATE_FILE", str(tmp_path / "blocks.json")), \
         patch.object(ipsblock, "LOCK_FILE", str(tmp_path / "lock")), \
         patch.object(ipsblock, "local_addresses", return_value={"192.168.90.200"}), \
         patch.object(ipsblock, "_load_chain", side_effect=lambda b: loaded.append(set(b))):
        yield loaded


class TestOffender:
    def test_priority_threshold(self):
        assert ipsblock.offender(alert(priority=2), config(max_priority=2)) == ATTACKER
        assert ipsblock.offender(alert(priority=3), config(max_priority=2)) is None

    def test_sid_blocks_whatever_the_priority(self):
        cfg = config(max_priority=0, sids=[9000001])
        assert ipsblock.offender(alert(priority=3, sid=9000001), cfg) == ATTACKER
        assert ipsblock.offender(alert(priority=1), cfg) is None

    @pytest.mark.parametrize("src", ["fe80::1", "0.0.0.0", "224.0.0.1", "255.255.255.255", "junk", None])
    def test_unblockable_sources_ignored(self, src):
        assert ipsblock.offender(alert(src=src), config()) is None

    def test_malformed_event_ignored(self):
        for event in ({}, [], {"alert": None}):
            assert ipsblock.offender(event, config()) is None


class TestConfig:
    def test_off_by_default(self):
        assert ipsblock.normalize_config(None)["enabled"] is False

    def test_wrong_types_replaced(self):
        cfg = ipsblock.normalize_config({"enabled": "yes", "passlist": None, "duration": 300})
        assert cfg["enabled"] is False
        assert cfg["passlist"] == ipsblock.DEFAULT_CONFIG["passlist"]
        assert cfg["duration"] == 300

    def test_default_passlist_covers_process_devices(self):
        networks, invalid = ipsblock.parse_passlist(ipsblock.DEFAULT_CONFIG["passlist"])
        assert not invalid
        assert all(ipsblock.is_passlisted(ip, networks) for ip in (PLC, HMI, "192.168.95.5"))
        assert not ipsblock.is_passlisted(ATTACKER, networks)

    def test_invalid_passlist_lines_reported(self):
        networks, invalid = ipsblock.parse_passlist(["10.0.0.0/8 # ok", "# note", "", "nope"])
        assert [str(n) for n in networks] == ["10.0.0.0/8"]
        assert invalid == ["nope"]


class TestUpdate:
    def test_blocks_offender(self, live):
        ipsblock.update(config(), [alert()])
        assert live == [{ATTACKER}]
        assert ipsblock.load_blocks()[ATTACKER]["sid"] == 1000

    def test_disabled_never_blocks(self, live):
        assert ipsblock.update(config(enabled=False), [alert()]) == {}
        assert live == []

    def test_passlist_and_router_never_blocked(self, live):
        assert ipsblock.update(config(), [alert(src=HMI), alert(src="192.168.90.200")]) == {}

    def test_expires(self, live):
        with patch("ipsblock.time.time", return_value=1000):
            ipsblock.update(config(duration=300), [alert()])
        with patch("ipsblock.time.time", return_value=1299):
            assert ATTACKER in ipsblock.update(config(duration=300))
        with patch("ipsblock.time.time", return_value=1301):
            assert ipsblock.update(config(duration=300)) == {}
        assert live == [{ATTACKER}, set()]

    def test_new_alert_restarts_timer_without_reloading_chain(self, live):
        with patch("ipsblock.time.time", return_value=1000):
            ipsblock.update(config(duration=300), [alert()])
        with patch("ipsblock.time.time", return_value=1200):
            block = ipsblock.update(config(duration=300), [alert()])[ATTACKER]
        assert (block["since"], block["expires"]) == (1000, 1500)
        assert len(live) == 1

    def test_zero_duration_never_expires(self, live):
        ipsblock.update(config(duration=0), [alert()])
        with patch("ipsblock.time.time", return_value=9e12):
            assert ATTACKER in ipsblock.update(config(duration=0))

    @pytest.mark.parametrize("cfg,remove", [
        (config(enabled=False), []),
        (config(passlist=[ATTACKER]), []),
        (config(), [ATTACKER]),
    ], ids=["disabled", "passlisted", "unblocked"])
    def test_block_removed(self, live, cfg, remove):
        ipsblock.update(config(), [alert()])
        assert ipsblock.update(cfg, remove=remove) == {}
        assert live[-1] == set()

    def test_failed_load_is_not_recorded_as_blocked(self, live):
        with patch.object(ipsblock, "_load_chain", side_effect=RuntimeError):
            with pytest.raises(RuntimeError):
                ipsblock.update(config(), [alert()])
        assert ipsblock.load_blocks() == {}

    def test_block_limit(self, live):
        with patch.object(ipsblock, "MAX_BLOCKS", 2):
            blocks = ipsblock.update(config(), [alert(src=f"10.0.0.{i}") for i in range(1, 5)])
        assert len(blocks) == 2


class TestAlertFollower:
    def test_only_new_complete_lines(self, tmp_path):
        log = tmp_path / "alerts.json"
        log.write_text('{"n": 0}\n')
        follower = ipsblock.AlertFollower(str(log))
        assert follower.read() == []
        with log.open("a") as f:
            f.write('{"n": 1}\nnot json\n{"n"')
        assert follower.read() == [{"n": 1}]
        with log.open("a") as f:
            f.write(': 2}\n')
        assert follower.read() == [{"n": 2}]

    def test_missing_truncated_and_rotated(self, tmp_path):
        log = tmp_path / "alerts.json"
        follower = ipsblock.AlertFollower(str(log))
        assert follower.read() == []
        log.write_text('{"n": 1, "pad": "xxxx"}\n')
        assert len(follower.read()) == 1
        log.write_text('{"n": 2}\n')
        assert follower.read() == [{"n": 2}]
        log.rename(tmp_path / "alerts.json.1")
        log.write_text('{"n": 3}\n')
        assert follower.read() == [{"n": 3}]


class TestFirewallHook:
    def test_jump_precedes_established_accept(self):
        result = flask_app.build_iptables_rules([])
        assert result.index("-A FORWARD -j IDSBLOCK") < result.index("ESTABLISHED,RELATED")

    def test_revert_does_not_import_the_jump_as_a_rule(self):
        with patch("subprocess.check_output", return_value="-A FORWARD -j IDSBLOCK\n"):
            assert flask_app.parse_iptables_rules() == []

    def test_chain_drops_both_directions(self):
        chain = ipsblock.build_chain([ATTACKER])
        assert f"-A IDSBLOCK -s {ATTACKER} -j IDSDROP" in chain
        assert f"-A IDSBLOCK -d {ATTACKER} -j IDSDROP" in chain


class TestSettingsRoute:
    FORM = {"enabled": "on", "max_priority": "2", "duration": "300",
            "sids": "9000001, 5", "passlist": "192.168.95.2 # PLC\r\n\r\n10.0.0.0/8"}

    def _post(self, role="admin", **overrides):
        flask_app.app.config["SECRET_KEY"] = "test"
        client = flask_app.app.test_client()
        with client.session_transaction() as sess:
            sess.update(logged_in=True, username="u", role=role)
        with patch.object(flask_app, "ips_config", ipsblock.normalize_config(None)), \
             patch.object(flask_app, "save_config") as save, \
             patch.object(ipsblock, "update") as update:
            client.post("/ids/block_offenders", data={**self.FORM, **overrides})
            return flask_app.ips_config, save.called and update.called

    def test_saved_and_applied(self):
        cfg, applied = self._post()
        assert applied
        assert cfg == {"enabled": True, "max_priority": 2, "duration": 300, "sids": [9000001, 5],
                       "passlist": ["192.168.95.2 # PLC", "10.0.0.0/8"]}

    @pytest.mark.parametrize("bad", [{"passlist": "nope"}, {"sids": "abc"}, {"duration": "7"},
                                     {"max_priority": "9"}])
    def test_invalid_input_changes_nothing(self, bad):
        cfg, applied = self._post(**bad)
        assert not applied and cfg["enabled"] is False

    def test_viewer_cannot_change(self):
        cfg, applied = self._post(role="viewer")
        assert not applied and cfg["enabled"] is False
