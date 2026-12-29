import Gio from 'gi://Gio';
import Meta from 'gi://Meta';
import Shell from 'gi://Shell';
import { Extension } from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';

const busName = 'io.github.highercomve.Slatejump.Windows';
const busPath = '/io/github/highercomve/Slatejump/Windows';
const schema = `<node><interface name="${busName}">
  <method name="List"><arg type="a(uss)" direction="out"/></method>
  <method name="Focus"><arg type="u" direction="in"/><arg type="b" direction="out"/></method>
</interface></node>`;

function windows() {
    return global.display.get_tab_list(Meta.TabList.NORMAL_ALL, null)
        .filter(window => !window.is_skip_taskbar())
        .slice(0, 512);
}

export default class SlatejumpWindows extends Extension {
    enable() {
        this.exported = Gio.DBusExportedObject.wrapJSObject(schema, this);
        this.exported.export(Gio.DBus.session, busPath);
        this.owner = Gio.bus_own_name_on_connection(Gio.DBus.session, busName,
            Gio.BusNameOwnerFlags.NONE, null, null);
    }

    disable() {
        Gio.bus_unown_name(this.owner);
        this.exported.unexport();
        this.exported = null;
    }

    List() {
        const tracker = Shell.WindowTracker.get_default();
        return windows().map(window => [
            window.get_stable_sequence(),
            (window.get_title() ?? '').slice(0, 1024),
            (tracker.get_window_app(window)?.get_id() ?? window.get_wm_class() ?? '').slice(0, 1024),
        ]);
    }

    Focus(id) {
        const target = windows().find(window => window.get_stable_sequence() === id);
        if (!target)
            return false;
        Main.activateWindow(target);
        return true;
    }
}
