#!/usr/bin/env python3
"""Unit & integration tests for AT-SPI2 Qt6/QML extraction stability in oma-use-a11y.py."""

from __future__ import annotations

import importlib.util
import time
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

REPO_DIR = Path(__file__).resolve().parent.parent
MOD_PATH = REPO_DIR / "lib" / "oma-use-a11y.py"
SPEC = importlib.util.spec_from_file_location("oma_use_a11y", MOD_PATH)
assert SPEC and SPEC.loader
a11y = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(a11y)


class FakeStateType:
    SHOWING = "SHOWING"
    VISIBLE = "VISIBLE"
    EDITABLE = "EDITABLE"
    FOCUSABLE = "FOCUSABLE"
    DEFUNCT = "DEFUNCT"


class FakeCoordType:
    SCREEN = 0
    WINDOW = 1


class FakeRelationType:
    LABELLED_BY = 1


class FakeStateSet:
    def __init__(self, states: set[str]):
        self._states = set(states)

    def contains(self, st):
        return st in self._states


class FakeRelation:
    def __init__(self, rel_type, targets):
        self._rel_type = rel_type
        self._targets = list(targets)

    def get_relation_type(self):
        return self._rel_type

    def get_n_targets(self):
        return len(self._targets)

    def get_target(self, idx):
        return self._targets[idx]


class FakeComponent:
    def __init__(self, screen_ext=None, window_ext=None, screen_raises=False, window_raises=False):
        self._screen = screen_ext
        self._window = window_ext
        self._screen_raises = screen_raises
        self._window_raises = window_raises

    def get_extents(self, ct):
        if ct == FakeCoordType.SCREEN:
            if self._screen_raises:
                raise RuntimeError("D-Bus error: node detached")
            return self._screen
        if ct == FakeCoordType.WINDOW:
            if self._window_raises:
                raise RuntimeError("D-Bus error: window extents unavailable")
            return self._window
        return None


class FakeText:
    def __init__(self, value: str, raises: bool = False):
        self._value = value
        self._raises = raises

    def get_character_count(self):
        if self._raises:
            raise RuntimeError("text iface detached")
        return len(self._value)

    def get_text(self, start: int, end: int):
        if self._raises:
            raise RuntimeError("text iface detached")
        return self._value[start:end]


def ext(x: int, y: int, w: int, h: int):
    return SimpleNamespace(x=x, y=y, width=w, height=h)


class FakeNode:
    def __init__(
        self,
        role: str,
        name: str = "",
        description: str = "",
        states: set[str] | None = None,
        comp: FakeComponent | None = None,
        text: FakeText | None = None,
        children: list | None = None,
        relations: list | None = None,
        pid: int | None = None,
        delay: float = 0.0,
        child_count_override: int | None = None,
        fail_on_child_idx: int | None = None,
        fail_states: bool = False,
        fail_comp: bool = False,
    ):
        self._role = role
        self._name = name
        self._description = description
        self._states = FakeStateSet(states if states is not None else {FakeStateType.VISIBLE, FakeStateType.SHOWING})
        self._comp = comp
        self._text = text
        self._children = list(children or [])
        self._relations = list(relations or [])
        self._pid = pid
        self._delay = delay
        self._child_count_override = child_count_override
        self._fail_on_child_idx = fail_on_child_idx
        self._fail_states = fail_states
        self._fail_comp = fail_comp

    def _tick(self):
        if self._delay > 0:
            time.sleep(self._delay)

    def get_role_name(self):
        self._tick()
        return self._role

    def get_name(self):
        return self._name

    def get_description(self):
        return self._description

    def get_process_id(self):
        return self._pid or -1

    def get_state_set(self):
        if self._fail_states:
            raise RuntimeError("GLib.Error: state set detached")
        return self._states

    def get_component_iface(self):
        if self._fail_comp:
            raise RuntimeError("GLib.Error: component detached")
        return self._comp

    def get_text_iface(self):
        return self._text

    def get_relation_set(self):
        return self._relations

    def get_child_count(self):
        if self._child_count_override is not None:
            return self._child_count_override
        return len(self._children)

    def get_child_at_index(self, idx: int):
        if self._fail_on_child_idx is not None and idx == self._fail_on_child_idx:
            raise RuntimeError(f"GLib.Error: child {idx} detached mid-walk")
        return self._children[idx]


def make_fake_atspi(apps: list[FakeNode]):
    desktop = FakeNode("desktop frame", "main", children=apps)

    class FakeAtspi:
        StateType = FakeStateType
        CoordType = FakeCoordType
        RelationType = FakeRelationType
        timeout_calls: list[tuple[int, int]] = []

        @staticmethod
        def set_timeout(val, startup):
            FakeAtspi.timeout_calls.append((val, startup))

        @staticmethod
        def get_desktop(_idx):
            return desktop

    return FakeAtspi


class TestAtspiQt6Stability(unittest.TestCase):
    def test_qt6_name_fallbacks_roles_and_window_coord_projection(self):
        # Qt Quick app with reverse-DNS app_id and PID match; window positioned at (200, 100)
        wins = [
            {"id": 42, "pid": 4242, "app_id": "org.example.notes", "title": "Notes", "focused": True, "rect": [200, 100, 800, 600]}
        ]

        # 1) Button with empty name -> resolved from child QML Text/label; SCREEN returns invalid sentinel -> falls back to WINDOW coords
        btn_label = FakeNode("label", name="Save Note")
        qml_button = FakeNode(
            "push button",
            name="",
            states={FakeStateType.VISIBLE},  # Qt6 Wayland often sets VISIBLE without SHOWING
            comp=FakeComponent(
                screen_ext=ext(-2147483648, -2147483648, 0, 0),
                window_ext=ext(20, 40, 120, 36),
            ),
            children=[btn_label],
        )

        # 2) Editable text field labelled via LABELLED_BY relation
        field_label = FakeNode("label", name="Search Notes")
        qml_input = FakeNode(
            "editable text",
            name="",
            states={FakeStateType.VISIBLE, FakeStateType.EDITABLE, FakeStateType.FOCUSABLE},
            comp=FakeComponent(screen_raises=True, window_ext=ext(20, 90, 300, 32)),
            relations=[FakeRelation(FakeRelationType.LABELLED_BY, [field_label])],
        )

        # 3) Button with name only in accessible description
        qml_icon_btn = FakeNode(
            "button",
            name="",
            description="Settings",
            comp=FakeComponent(screen_ext=ext(740, 10, 40, 36)),
        )

        # 4) Defunct recycled delegate -> must be skipped completely
        defunct_btn = FakeNode(
            "push button",
            name="Stale Recycled Row",
            states={FakeStateType.VISIBLE, FakeStateType.SHOWING, FakeStateType.DEFUNCT},
            comp=FakeComponent(window_ext=ext(20, 200, 200, 30)),
        )

        frame = FakeNode(
            "frame",
            name="Notes",
            pid=4242,
            children=[qml_button, qml_input, qml_icon_btn, defunct_btn],
        )
        app = FakeNode("application", name="notes", pid=4242, children=[frame])
        fake_atspi = make_fake_atspi([app])

        with mock.patch.object(a11y, "_load_atspi", return_value=fake_atspi), \
             mock.patch.object(a11y, "get_sway_windows", return_value=wins):
            items = a11y.collect_tree(swaysock="/fake/sock")

        names = [it["name"] for it in items]
        self.assertEqual(names, ["Settings", "Save Note", "Search Notes"])
        self.assertNotIn("Stale Recycled Row", names)

        save = next(it for it in items if it["name"] == "Save Note")
        self.assertEqual(save["role"], "button")
        self.assertEqual(save["window_id"], 42)
        # Window at (200,100) + local (20,40,120,36) => global [220, 140, 120, 36], center (280, 158)
        self.assertEqual(save["box"], [220, 140, 120, 36])
        self.assertEqual((save["cx"], save["cy"]), (280, 158))

        inp = next(it for it in items if it["name"] == "Search Notes")
        self.assertEqual(inp["role"], "text")
        self.assertTrue(inp["editable"])
        self.assertEqual(inp["box"], [220, 190, 300, 32])

    def test_detached_nodes_mid_walk_do_not_abort_siblings_or_subtrees(self):
        wins = [{"id": 7, "pid": 77, "app_id": "demo", "title": "Demo", "focused": True, "rect": [0, 0, 1000, 800]}]

        # Container whose get_state_set() and get_component_iface() fail, yet has valid child button!
        good_nested = FakeNode(
            "push button",
            name="Surviving Nested Button",
            comp=FakeComponent(screen_ext=ext(50, 50, 100, 30)),
        )
        flaky_panel = FakeNode(
            "panel",
            name="Flaky",
            fail_states=True,
            fail_comp=True,
            children=[good_nested],
        )

        # Child index 1 raises detached error; child index 2 MUST still be visited!
        sibling_after_detached = FakeNode(
            "push button",
            name="Sibling After Detached",
            comp=FakeComponent(screen_ext=ext(50, 120, 140, 30)),
        )
        # Negative child count sentinel (-1) must not crash
        neg_children_node = FakeNode("panel", name="BrokenCount", child_count_override=-1)

        frame = FakeNode(
            "frame",
            name="Demo",
            pid=77,
            fail_on_child_idx=1,
            children=[flaky_panel, FakeNode("panel", "WillRaise"), sibling_after_detached, neg_children_node],
        )
        app = FakeNode("application", name="demo", pid=77, children=[frame])
        fake_atspi = make_fake_atspi([app])

        with mock.patch.object(a11y, "_load_atspi", return_value=fake_atspi), \
             mock.patch.object(a11y, "get_sway_windows", return_value=wins):
            items = a11y.collect_tree(swaysock="/fake/sock")

        names = [it["name"] for it in items]
        self.assertIn("Surviving Nested Button", names)
        self.assertIn("Sibling After Detached", names)

    def test_slow_atspi_bus_respects_timeout_and_does_not_starve_other_apps(self):
        # App 1 is slow (many 0.06s nodes); App 2 is fast and healthy.
        slow_children = [
            FakeNode("push button", name=f"Slow {i}", delay=0.06, comp=FakeComponent(screen_ext=ext(10, 10 + i * 20, 80, 18)))
            for i in range(25)
        ]
        slow_app = FakeNode("application", name="slow-qt", children=[FakeNode("frame", name="SlowWin", children=slow_children)])

        fast_btn = FakeNode("push button", name="Fast Healthy Button", comp=FakeComponent(screen_ext=ext(20, 20, 120, 32)))
        fast_app = FakeNode("application", name="fast-app", children=[FakeNode("frame", name="FastWin", children=[fast_btn])])

        fake_atspi = make_fake_atspi([slow_app, fast_app])
        t0 = time.monotonic()
        with mock.patch.object(a11y, "_load_atspi", return_value=fake_atspi), \
             mock.patch.object(a11y, "get_sway_windows", return_value=[]):
            items = a11y.collect_tree(timeout_sec=0.45)
        elapsed = time.monotonic() - t0

        # Must finish promptly near timeout rather than walking all 25 * 0.06s = 1.5s
        self.assertLess(elapsed, 1.0)
        # Fast healthy app must NOT be starved by slow_app
        names = [it["name"] for it in items]
        self.assertIn("Fast Healthy Button", names)

    def test_collect_text_resilient_to_detached_text_iface_and_defunct(self):
        wins = [{"id": 9, "pid": 99, "app_id": "org.example.reader", "title": "Reader", "focused": True, "rect": [100, 50, 900, 700]}]
        broken_text = FakeNode(
            "label",
            name="Fallback Name Text",
            text=FakeText("ignored", raises=True),
            comp=FakeComponent(window_ext=ext(10, 10, 200, 24)),
        )
        ok_text = FakeNode(
            "paragraph",
            name="",
            text=FakeText("Hello\ufffcQt6 Wayland"),
            comp=FakeComponent(screen_raises=True, window_ext=ext(10, 50, 300, 24)),
        )
        defunct_text = FakeNode(
            "label",
            name="Should Not Appear",
            states={FakeStateType.VISIBLE, FakeStateType.DEFUNCT},
        )
        frame = FakeNode("frame", name="Reader", pid=99, children=[broken_text, ok_text, defunct_text])
        app = FakeNode("application", name="reader", pid=99, children=[frame])
        fake_atspi = make_fake_atspi([app])

        with mock.patch.object(a11y, "_load_atspi", return_value=fake_atspi), \
             mock.patch.object(a11y, "get_sway_windows", return_value=wins):
            chunks = a11y.collect_text(swaysock="/fake/sock")

        texts = [c["text"] for c in chunks]
        self.assertEqual(texts, ["Fallback Name Text", "Hello Qt6 Wayland"])

    def test_match_window_rect_pid_and_reverse_dns(self):
        wins = [
            {"id": 1, "pid": 1001, "app_id": "org.kde.kate", "title": "Untitled", "focused": False, "rect": [0, 0, 800, 600]},
            {"id": 2, "pid": 1002, "app_id": "foot", "title": "shell", "focused": True, "rect": [800, 0, 800, 600]},
        ]
        m1 = a11y.match_window_rect("kate", "", 0, 0, wins)
        assert m1 is not None
        self.assertEqual(m1["id"], 1)

        m2 = a11y.match_window_rect("unknown", "", 0, 0, wins, pid=1001)
        assert m2 is not None
        self.assertEqual(m2["id"], 1)

    def test_desktop_get_child_count_error_and_bare_save_refs_filename(self):
        import os
        import tempfile

        class BrokenDesktop:
            def get_child_count(self):
                raise RuntimeError("D-Bus session lost")

        class FakeBrokenAtspi:
            @staticmethod
            def get_desktop(_idx):
                return BrokenDesktop()

        with mock.patch.object(a11y, "_load_atspi", return_value=FakeBrokenAtspi):
            with self.assertRaises(RuntimeError) as ctx1:
                a11y.collect_tree()
            self.assertIn("AT-SPI2 desktop unreachable", str(ctx1.exception))
            with self.assertRaises(RuntimeError) as ctx2:
                a11y.collect_text()
            self.assertIn("AT-SPI2 desktop unreachable", str(ctx2.exception))

        # Relative bare filename with empty dirname must succeed without FileNotFoundError
        orig_cwd = os.getcwd()
        with tempfile.TemporaryDirectory() as td:
            try:
                os.chdir(td)
                a11y._save_refs_file("refs.json", [{"ref": 1, "name": "OK"}])
                self.assertTrue((Path(td) / "refs.json").is_file())
            finally:
                os.chdir(orig_cwd)


if __name__ == "__main__":
    unittest.main()
