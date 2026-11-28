/// The `swiftty` API every context starts with. It is compiled in, not a
/// bundle resource, so processes that ship without SwifttyJS's resources
/// (the gateway, `swifttyd`, `swmux`) can still evaluate `config.js` for
/// its settings.
enum RuntimeScript {
  static let source = #"""
    (() => {
      const jsonc = __jsonc;
      delete globalThis.__jsonc;
      const environment = __environment;
      delete globalThis.__environment;
      const filters = {};
      const listeners = {command: [], directory: [], status: []};
      // Lifecycle hooks: `swiftty.events.<method>` -> listener list.
      const hooks = {
        onTitleChanged: 'title', onBell: 'bell', onNotification: 'notification',
        onProgressChanged: 'progress', onProcessExited: 'exit',
        onWorkspaceCreated: 'workspaceCreated', onWorkspaceClosed: 'workspaceClosed',
        onWorkspaceRenamed: 'workspaceRenamed', onLayoutChanged: 'layout',
        onTabCreated: 'tabCreated', onTabClosed: 'tabClosed',
        onTabRenamed: 'tabRenamed', onActiveTabChanged: 'activeTab',
        onPaneCreated: 'paneCreated', onPaneClosed: 'paneClosed',
        onClientAttached: 'clientAttached', onClientDetached: 'clientDetached',
        onClientConnected: 'clientConnected', onClientDisconnected: 'clientDisconnected',
        onForegroundProcessChanged: 'foreground', onClipboardWritten: 'clipboard',
        onClientChanged: 'clientChanged', onClientConnectionChanged: 'clientConnection',
        onAdmissionChanged: 'admission', onConfigurationChanged: 'configuration',
        onHostsChanged: 'hosts', onTailscaleStatusChanged: 'tailscale'
      };
      const subscribe = __subscribe;
      delete globalThis.__subscribe;
      for (const event of Object.values(hooks)) listeners[event] = [];
      const keybindings = new Map();
      const items = new Map();
      const host = __host;
      const identifier = __identifier;
      delete globalThis.__host;
      delete globalThis.__identifier;
      let activePane = null;
      function emit(action) { host(JSON.stringify(action)); }
      const actions = new Set(__actions);
      delete globalThis.__actions;
      function bounds(value) {
        if ([value.x, value.y, value.w, value.h].some(n => typeof n !== 'number' || !Number.isFinite(n))) {
          throw new TypeError('Float bounds are x, y, w, h fractions of the tab');
        }
        return {x: value.x, y: value.y, w: value.w, h: value.h};
      }
      function pane(id) {
        return Object.freeze({
          id,
          write(text) { emit({kind: 'write', pane: id, text: String(text)}); },
          action(name, options = {}) {
            name = String(name);
            if (!actions.has(name)) throw new TypeError(`Unknown workspace action ${name}`);
            const action = {kind: 'action', action: name, pane: id};
            if (name === 'split_right' || name === 'split_down') {
              const child = identifier();
              emit({...action, id: child});
              return pane(child);
            }
            if (name === 'float_pane' && options.bounds != null) action.bounds = bounds(options.bounds);
            if (name === 'dock_pane') {
              if (options.direction !== undefined && !['right', 'down'].includes(options.direction)) {
                throw new TypeError('Dock direction must be right or down');
              }
              if (options.beside != null) action.id = String(options.beside);
              if (options.direction !== undefined) action.direction = options.direction;
            }
            emit(action);
          }
        });
      }
      function color(value) {
        if (value == null || typeof value === 'string') return value;
        if (typeof value !== 'object') throw new TypeError('Invalid status color');
        const {red, green, blue, alpha = 1} = value;
        if (![red, green, blue, alpha].every(x => Number.isFinite(x) && x >= 0 && x <= 1)) {
          throw new TypeError('Color channels must be in 0...1');
        }
        return {red, green, blue, alpha};
      }
      function refresh(id) {
        const item = items.get(id);
        if (!item) return;
        const output = item.render();
        const result = typeof output === 'string' ? {text: output} : output;
        if (!result || typeof result.text !== 'string') throw new TypeError('Status render must return text');
        emit({kind: 'status', status: {
          id, align: item.align, text: result.text,
          color: color(result.color), backgroundColor: color(result.backgroundColor)
        }});
      }
      function callback(value) {
        if (typeof value !== 'function') throw new TypeError('Expected a function');
        return value;
      }
      function jsoncValue(operation, value) {
        if (typeof value !== 'string') throw new TypeError('JSONC input must be a string');
        const result = jsonc(operation, value);
        if (result.error) {
          const error = result.syntax ? new SyntaxError(result.error) : new Error(result.error);
          if (result.line !== undefined) error.line = result.line;
          if (result.column !== undefined) error.column = result.column;
          throw error;
        }
        return JSON.parse(result.json);
      }
      // `swiftty.configure`'s settings as JSON; null until it is called.
      let settings = null;
      globalThis.swiftty = {
        configure(value) {
          if (value === null || typeof value !== 'object' || Array.isArray(value)) {
            throw new TypeError('swiftty.configure takes a settings object');
          }
          settings = JSON.stringify(value);
        },
        jsonc: Object.freeze({
          parse(text) { return jsoncValue('parse', text); },
          read(path) { return jsoncValue('read', path); }
        }),
        get currentPane() {
          if (!activePane) throw new Error('No active terminal pane');
          return pane(activePane);
        },
        action(name, options) { return swiftty.currentPane.action(name, options); },
        ui: {
          setBadge(text) { emit({kind: 'badge', text: String(text)}); },
          setTabIcon(text) { emit({kind: 'tabIcon', pane: activePane, text: String(text)}); },
          setPaneIcon(name) { emit({kind: 'paneIcon', pane: activePane, text: String(name)}); },
          notify(title, text) { emit({kind: 'notification', title: String(title), text: String(text)}); },
          registerStatusItem(id, options) {
            id = String(id);
            if (!id || !options || !['left', 'right'].includes(options.align)) {
              throw new TypeError('Status item requires an id and left/right alignment');
            }
            const interval = options.refreshInterval;
            if (interval !== undefined && (!Number.isFinite(interval) || interval <= 0)) {
              throw new TypeError('Refresh interval must be positive and finite');
            }
            items.set(id, {align: options.align, render: callback(options.render),
              interval: interval === undefined ? 0 : interval * 1000,
              next: Date.now() + (interval || 0) * 1000});
            refresh(id);
          },
          refreshStatusItem(id) { refresh(String(id)); }
        },
        env(key, fallback = '') {
          return Object.prototype.hasOwnProperty.call(environment, key)
            ? environment[key] : String(fallback ?? '');
        },
        filter: {
          onStdout(fn) { filters.stdout = callback(fn); },
          onStdin(fn) { filters.stdin = callback(fn); }
        },
        events: {
          onStatusChanged(fn) { listeners.status.push(callback(fn)); },
          onCommandFinished(fn) { listeners.command.push(callback(fn)); },
          onDirectoryChanged(fn) { listeners.directory.push(callback(fn)); },
          ...Object.fromEntries(Object.entries(hooks).map(([method, event]) =>
            [method, fn => { listeners[event].push(callback(fn)); subscribe(event); }])),
          registerKeybinding(name, fn) {
            name = String(name);
            if (!/^[A-Za-z0-9_.-]{1,128}$/.test(name)) {
              throw new TypeError('Keybinding handler names are 1-128 letters, digits, _, - or .');
            }
            keybindings.set(name, callback(fn));
          }
        }
      };
      function inPane(id, fn) {
        const previous = activePane;
        if (id != null) activePane = id;
        try { return fn(); } finally { activePane = previous; }
      }
      globalThis.__filter = (stream, text, id) => inPane(id, () => {
        const result = filters[stream]?.(text);
        if (result == null) return text;
        if (typeof result !== 'string') throw new TypeError('Filter must return a string');
        return result;
      });
      globalThis.__emit = (event, args, id) => inPane(id, () => {
        for (const fn of [...listeners[event]]) {
          try { fn(...args); } catch (error) { emit({kind: 'error', text: String(error)}); }
        }
      });
      globalThis.__event = (event, json, id) => {
        if (listeners[event]?.length) globalThis.__emit(event, JSON.parse(json), id);
      };
      globalThis.__status = (json, id) => globalThis.__emit("status", [JSON.parse(json)], id);
      globalThis.__keybinding = (name, id) => inPane(id, () => {
        const fn = keybindings.get(name);
        if (!fn) return false;
        try { fn(); } catch (error) { emit({kind: 'error', text: String(error)}); }
        return true;
      });
      // A terminated entry unwinds without running `finally`, so the host
      // restores the focused pane itself.
      let focusedPane = activePane;
      globalThis.__activePane = id => { activePane = id; focusedPane = id; };
      globalThis.__settings = () => settings;
      globalThis.__recover = () => { activePane = focusedPane; };
      globalThis.__tick = now => {
        for (const [id, item] of items) {
          if (item.interval && now >= item.next) {
            item.next = now + item.interval;
            try { refresh(id); } catch (error) { emit({kind: 'error', text: String(error)}); }
          }
        }
      };
    })();
    """#
}
