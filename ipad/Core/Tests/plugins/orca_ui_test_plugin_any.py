# /// script
# requires-python = ">=3.12"
#
# [tool.orcaslicer.plugin]
# name = "UI Test"
# description = "OrcaSlicer's test of the plugin windows, progress dialogs, notifications and tabs."
# author = "OrcaSlicer"
# version = "0.0.1"
# ///
"""The parts of orca.host.ui that upstream's samples leave out. The app flow t78 runs it."""
import threading
import time

import orca

PAGE = """<h3 id="head">%s</h3><p id="status">waiting</p>
<script>
orca.onMessage(function (m) { document.getElementById("status").textContent = m.text; });
orca.postMessage({command: "hello"});
</script>"""


class WindowTest(orca.script.ScriptPluginCapabilityBase):
    window = None

    def get_name(self):
        return "Window Test"

    def execute(self):
        self.window = orca.host.ui.create_window(html=PAGE % "Window", title="Window Test", width=420, height=300,
                                                 on_message=self.on_message, on_close=self.on_close)
        return orca.ExecutionResult.success("opened")

    def say(self, text):
        if self.window is not None:
            self.window.post({"text": text})

    def on_message(self, message):
        command = (message or {}).get("command")
        if command == "hello":
            self.say("hello from Python")
        elif command == "progress":
            # wxPD_CAN_ABORT | wxPD_APP_MODAL | wxPD_AUTO_HIDE
            threading.Thread(target=self.work, args=(orca.host.ui.create_progress_dialog("Working", "Step 0", 100, 7),), daemon=True).start()
        elif command == "notify":
            level = orca.host.ui.NotificationLevel.WarningNotificationLevel
            orca.host.ui.push_notification(level, "A plugin's warning.", "Click here", self.clicked)

    def work(self, dialog):
        step = 0
        while step < 90 and dialog.update(step, "Step %d" % step):
            step += 1
            time.sleep(0.1)
        dialog.close()
        self.say("cancelled" if step < 90 else "finished")

    def clicked(self):
        self.say("clicked")
        return True

    def on_close(self):
        self.window = None


class PageTest(orca.pages.PagesPluginCapabilityBase):
    def get_name(self):
        return "Test Page"

    def get_ui(self):
        return PAGE % "Page"

    def on_message(self, message):
        if (message or {}).get("command") == "hello":
            self.post_message({"text": "hello from the page's plugin"})


@orca.plugin
class UiTestPlugin(orca.base):
    def register_capabilities(self):
        orca.register_capability(WindowTest)
        orca.register_capability(PageTest)
