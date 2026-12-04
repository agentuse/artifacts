(() => {
  // Renders a Claude Design artboard (.dc.html) without the Design editor:
  // {{holes}}, loops, conditions, events and a DCLogic class with state.
  // The converter turned <sc-for>/<sc-if> into <template data-dc-for|data-dc-if>,
  // which the HTML parser accepts anywhere, tables included.
  const style = document.createElement("style");
  style.textContent = "x-dc{display:contents}x-dc:not([data-dc-ready]){visibility:hidden}";
  document.head.appendChild(style);

  const HOLE = /\{\{\s*([^}]+?)\s*\}\}/g;
  const WHOLE = /^\s*\{\{\s*([^}]+?)\s*\}\}\s*$/;
  const lookup = (path, scope) => {
    if (path === "true") return true;
    if (path === "false") return false;
    if (path === "null") return null;
    if (/^-?\d+(\.\d+)?$/.test(path)) return Number(path);
    if (/^(['"]).*\1$/.test(path)) return path.slice(1, -1);
    return path.split(".").reduce((value, key) => (value == null ? undefined : value[key]), scope);
  };
  const text = (value) => (value == null ? "" : String(value));
  const interpolate = (source, scope) => source.replace(HOLE, (_, path) => text(lookup(path, scope)));

  class DCLogic {
    constructor(props) {
      this.props = props;
      this.state = {};
    }
    setState(update) {
      const next = typeof update === "function" ? update(this.state, this.props) : update;
      this.state = { ...this.state, ...next };
      this.__schedule();
    }
    forceUpdate() {
      this.__schedule();
    }
    renderVals() {
      return {};
    }
  }

  const render = (nodes, scope, out) => {
    for (const node of nodes) {
      if (node.nodeType === Node.TEXT_NODE) {
        out.push(document.createTextNode(node.data.includes("{{") ? interpolate(node.data, scope) : node.data));
        continue;
      }
      if (node.nodeType !== Node.ELEMENT_NODE) continue;
      if (node.localName === "template" && node.hasAttribute("data-dc-for")) {
        const list = valueOf(node.getAttribute("list"), scope);
        const as = node.getAttribute("as") || "item";
        (Array.isArray(list) ? list : []).forEach((item, index) => {
          render(node.content.childNodes, { ...scope, [as]: item, $index: index }, out);
        });
        continue;
      }
      if (node.localName === "template" && node.hasAttribute("data-dc-if")) {
        if (valueOf(node.getAttribute("value"), scope)) render(node.content.childNodes, scope, out);
        continue;
      }
      const el = node.cloneNode(false);
      el.__dcOn = {};
      for (const attr of [...node.attributes]) {
        if (!attr.value.includes("{{")) continue;
        const whole = WHOLE.exec(attr.value);
        if (attr.name.startsWith("on")) {
          el.removeAttribute(attr.name);
          const fn = whole ? lookup(whole[1], scope) : undefined;
          if (typeof fn === "function") el.__dcOn[attr.name.slice(2)] = fn;
          continue;
        }
        const value = whole ? lookup(whole[1], scope) : interpolate(attr.value, scope);
        if (value === false || value == null) el.removeAttribute(attr.name);
        else el.setAttribute(attr.name, value === true ? "" : text(value));
      }
      const kids = [];
      render((node.localName === "template" ? node.content : node).childNodes, scope, kids);
      for (const kid of kids) (el.localName === "template" ? el.content : el).appendChild(kid);
      out.push(el);
    }
    return out;
  };
  const valueOf = (attr, scope) => {
    const whole = WHOLE.exec(attr || "");
    return whole ? lookup(whole[1], scope) : attr;
  };

  const listen = (el) => {
    el.__dcBound = el.__dcBound || new Set();
    for (const type of Object.keys(el.__dcOn || {})) {
      if (el.__dcBound.has(type)) continue;
      el.__dcBound.add(type);
      el.addEventListener(type, (event) => {
        const fn = el.__dcOn && el.__dcOn[type];
        if (fn) fn(event);
      });
    }
  };
  const bindAll = (node) => {
    if (node.nodeType !== Node.ELEMENT_NODE) return;
    listen(node);
    for (const kid of node.childNodes) bindAll(kid);
  };

  // Patch the live DOM to match the new render, keeping elements that stay, so CSS transitions run.
  const morph = (parent, next) => {
    const old = [...parent.childNodes];
    next.forEach((fresh, i) => {
      const current = old[i];
      if (!current || current.nodeType !== fresh.nodeType || current.nodeName !== fresh.nodeName) {
        bindAll(fresh);
        if (current) parent.replaceChild(fresh, current);
        else parent.appendChild(fresh);
        return;
      }
      if (fresh.nodeType === Node.TEXT_NODE) {
        if (current.data !== fresh.data) current.data = fresh.data;
        return;
      }
      for (const attr of [...current.attributes]) if (!fresh.hasAttribute(attr.name)) current.removeAttribute(attr.name);
      for (const attr of [...fresh.attributes]) if (current.getAttribute(attr.name) !== attr.value) current.setAttribute(attr.name, attr.value);
      current.__dcOn = fresh.__dcOn;
      listen(current);
      if (current.localName === "template") current.content.replaceChildren(...fresh.content.childNodes);
      else morph(current, [...fresh.childNodes]);
    });
    for (const extra of old.slice(next.length)) extra.remove();
  };

  const start = () => {
    const root = document.querySelector("x-dc");
    const logic = document.querySelector('script[type="text/x-dc"]');
    if (!root) return;
    const helmet = root.querySelector(":scope > helmet");
    if (helmet) {
      for (const kid of [...helmet.childNodes]) document.head.appendChild(kid);
      helmet.remove();
    }
    const source = document.createDocumentFragment();
    source.append(...root.childNodes);

    let props = {};
    try {
      const declared = JSON.parse((logic && logic.getAttribute("data-props")) || "{}");
      for (const [name, spec] of Object.entries(declared)) {
        if (name !== "$preview" && spec && typeof spec === "object" && "default" in spec) props[name] = spec.default;
      }
    } catch {}
    let Component = DCLogic;
    try {
      if (logic) Component = new Function("DCLogic", logic.textContent + "\nreturn Component;")(DCLogic);
    } catch (error) {
      console.error("design runtime: the logic script failed", error);
    }
    const component = new Component(props);
    let queued = false;
    let mounted = false;
    const paint = () => {
      queued = false;
      const prevState = component.__lastState;
      morph(root, render(source.childNodes, component.renderVals() || {}, []));
      component.__lastState = component.state;
      if (mounted && component.componentDidUpdate) component.componentDidUpdate(props, prevState);
    };
    component.__schedule = () => {
      if (queued || !mounted) return;
      queued = true;
      queueMicrotask(paint);
    };
    paint();
    root.setAttribute("data-dc-ready", "");
    mounted = true;
    if (component.componentDidMount) component.componentDidMount();
  };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", start);
  else start();
})();
