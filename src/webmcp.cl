// W3C WebMCP (`navigator.modelContext` + declarative `<form toolname="...">`)
// discovery, bootstrap shim, and bounded tool invocation.

use serde_json::Value;

pub const MAX_TOOLS: usize = 256;
pub const MAX_TOOL_NAME: usize = 128;
pub const MAX_DESCRIPTION: usize = 1024;
pub const MAX_SCHEMA_BYTES: usize = 16 * 1024;

/// Document-start shim providing `navigator.modelContext` when the underlying engine
/// does not yet expose it natively, enabling WebMCP-enabled pages to register tools.
pub const BOOTSTRAP_JS: &str = r#"(() => {
  try {
    if (typeof navigator === 'undefined') return;
    const NAME_RE = /^[A-Za-z0-9_.\-]{1,128}$/;
    const MAX_TOOLS = 256;
    const state = window.__ckWebMcp || { tools: new Map(), version: 1 };
    if (!window.__ckWebMcp) {
      Object.defineProperty(window, '__ckWebMcp', { value: state, enumerable: false, configurable: true });
    }
    const validate = (def) => {
      if (!def || typeof def !== 'object') throw new TypeError('tool definition must be an object');
      const name = String(def.name || '');
      if (!NAME_RE.test(name)) throw new DOMException('Invalid WebMCP tool name: ' + name, 'InvalidStateError');
      if (typeof def.execute !== 'function') throw new TypeError('WebMCP tool requires an execute function');
      return {
        name,
        title: typeof def.title === 'string' ? def.title : '',
        description: typeof def.description === 'string' ? def.description : '',
        inputSchema: def.inputSchema && typeof def.inputSchema === 'object' ? def.inputSchema : { type: 'object', properties: {} },
        outputSchema: def.outputSchema && typeof def.outputSchema === 'object' ? def.outputSchema : null,
        annotations: def.annotations && typeof def.annotations === 'object' ? def.annotations : null,
        execute: def.execute,
      };
    };
    if (!navigator.modelContext) {
      const ctx = {
        registerTool(def) {
          const t = validate(def);
          if (!state.tools.has(t.name) && state.tools.size >= MAX_TOOLS) {
            throw new DOMException('WebMCP tool limit reached', 'QuotaExceededError');
          }
          state.tools.set(t.name, t);
        },
        unregisterTool(name) {
          state.tools.delete(String(name || ''));
        },
        provideContext(opts) {
          state.tools.clear();
          const list = opts && Array.isArray(opts.tools) ? opts.tools : [];
          for (const def of list) {
            if (state.tools.size >= MAX_TOOLS) break;
            const t = validate(def);
            state.tools.set(t.name, t);
          }
        },
        clearContext() {
          state.tools.clear();
        },
        getTools() {
          return Array.from(state.tools.values()).map((t) => ({
            name: t.name,
            title: t.title,
            description: t.description,
            inputSchema: t.inputSchema,
            outputSchema: t.outputSchema,
            annotations: t.annotations,
          }));
        },
      };
      try {
        Object.defineProperty(navigator, 'modelContext', { value: ctx, enumerable: true, configurable: true });
      } catch (e) {
        navigator.modelContext = ctx;
      }
    }
  } catch (e) {}
})();"#;

/// Discovers both imperative `navigator.modelContext` tools and declarative
/// `<form toolname="..." tooldescription="...">` forms on the current page.
pub const DISCOVER_JS: &str = r#"(() => {
  const MAX_TOOLS = 256;
  const MAX_DESC = 1024;
  const MAX_SCHEMA = 16384;
  const NAME_RE = /^[A-Za-z0-9_.\-]{1,128}$/;
  const clip = (s, n) => {
    const str = typeof s === 'string' ? s.trim() : '';
    return str.length > n ? str.slice(0, n) : str;
  };
  const safeSchema = (schema) => {
    const fallback = { type: 'object', properties: {} };
    if (!schema || typeof schema !== 'object') return fallback;
    try {
      const s = JSON.stringify(schema);
      if (s.length <= MAX_SCHEMA) return JSON.parse(s);
    } catch (e) {}
    return fallback;
  };
  const seen = new Set();
  const out = [];

  // 1. Imperative tools registered via navigator.modelContext
  const impList = [];
  if (window.__ckWebMcp && window.__ckWebMcp.tools instanceof Map) {
    for (const t of window.__ckWebMcp.tools.values()) impList.push(t);
  } else if (typeof navigator !== 'undefined' && navigator.modelContext && typeof navigator.modelContext.getTools === 'function') {
    try {
      for (const t of navigator.modelContext.getTools() || []) impList.push(t);
    } catch (e) {}
  }
  for (const t of impList) {
    if (out.length >= MAX_TOOLS) break;
    const name = typeof t.name === 'string' ? t.name : '';
    if (!NAME_RE.test(name) || seen.has(name)) continue;
    seen.add(name);
    const entry = {
      name,
      description: clip(t.description || t.title || '', MAX_DESC),
      inputSchema: safeSchema(t.inputSchema),
      kind: 'imperative',
    };
    if (t.title) entry.title = clip(t.title, 256);
    if (t.annotations && typeof t.annotations === 'object') entry.annotations = t.annotations;
    out.push(entry);
  }

  // 2. Declarative HTML forms with toolname + tooldescription attributes
  const labelFor = (el) => {
    const explicit = el.getAttribute('toolparamdescription');
    if (explicit && explicit.trim()) return explicit.trim();
    if (el.id) {
      const lb = document.querySelector('label[for="' + CSS.escape(el.id) + '"]');
      if (lb && lb.textContent) return lb.textContent.trim();
    }
    const parentLabel = el.closest && el.closest('label');
    if (parentLabel && parentLabel.textContent) return parentLabel.textContent.trim();
    return el.getAttribute('aria-label') || el.getAttribute('placeholder') || el.getAttribute('title') || '';
  };

  const forms = document.querySelectorAll('form[toolname]');
  for (const form of forms) {
    if (out.length >= MAX_TOOLS) break;
    const name = (form.getAttribute('toolname') || '').trim();
    if (!NAME_RE.test(name) || seen.has(name)) continue;
    seen.add(name);
    const props = {};
    const required = [];
    const controls = form.elements ? Array.from(form.elements) : [];
    for (const el of controls) {
      if (!el || el.disabled) continue;
      const tag = (el.tagName || '').toLowerCase();
      if (tag !== 'input' && tag !== 'select' && tag !== 'textarea') continue;
      const type = (el.getAttribute('type') || (tag === 'input' ? 'text' : tag)).toLowerCase();
      if (type === 'submit' || type === 'button' || type === 'reset' || type === 'image' || type === 'hidden') continue;
      const fieldName = (el.getAttribute('toolparamtitle') || el.getAttribute('name') || '').trim();
      if (!fieldName) continue;
      if (props[fieldName]) continue;
      const prop = {};
      if (type === 'checkbox') {
        prop.type = 'boolean';
      } else if (type === 'number' || type === 'range') {
        prop.type = 'number';
        if (el.min !== '' && el.min !== undefined && !Number.isNaN(Number(el.min))) prop.minimum = Number(el.min);
        if (el.max !== '' && el.max !== undefined && !Number.isNaN(Number(el.max))) prop.maximum = Number(el.max);
      } else if (tag === 'select') {
        prop.type = 'string';
        const vals = Array.from(el.options || []).map((o) => o.value).filter((v) => v !== '');
        if (vals.length > 0) prop.enum = vals;
      } else {
        prop.type = 'string';
      }
      const desc = clip(labelFor(el), 256);
      if (desc) prop.description = desc;
      props[fieldName] = prop;
      if (el.required) required.push(fieldName);
    }
    const schema = { type: 'object', properties: props };
    if (required.length > 0) schema.required = required;
    out.push({
      name,
      description: clip(form.getAttribute('tooldescription') || '', MAX_DESC),
      inputSchema: safeSchema(schema),
      kind: 'declarative',
      annotations: {
        autosubmit: form.hasAttribute('toolautosubmit'),
      },
    });
  }

  return { url: window.location ? window.location.href : '', tools: out };
})()"#;

/// Builds an async JS snippet that invokes either an imperative WebMCP tool or a
/// declarative `<form toolname="...">` tool with `args`.
pub fn invoke_js(name: &str, args: &Value) -> String {
    let name_json = serde_json::to_string(name).unwrap_or_else(|_| "\"\"".to_string());
    let args_json = serde_json::to_string(args).unwrap_or_else(|_| "{}".to_string());
    format!(
        r#"(async () => {{
  const toolName = {name};
  const input = {args};
  const obj = (input && typeof input === 'object' && !Array.isArray(input)) ? input : {{}};

  // 1. Imperative tool
  const imp = window.__ckWebMcp && window.__ckWebMcp.tools instanceof Map ? window.__ckWebMcp.tools.get(toolName) : null;
  if (imp && typeof imp.execute === 'function') {{
    const ac = typeof AbortController !== 'undefined' ? new AbortController() : {{ signal: {{ aborted: false }}, abort() {{}} }};
    try {{
      const result = await imp.execute(obj, {{ signal: ac.signal }});
      let safeResult = result === undefined ? null : result;
      try {{ JSON.stringify(safeResult); }} catch (_) {{ safeResult = String(result); }}
      return {{ ok: true, kind: 'imperative', name: toolName, result: safeResult }};
    }} catch (err) {{
      return {{ ok: false, kind: 'imperative', name: toolName, error: String(err && err.message ? err.message : err) }};
    }}
  }}

  // 2. Declarative <form toolname="...">
  const forms = document.querySelectorAll('form[toolname]');
  let targetForm = null;
  for (const f of forms) {{
    if ((f.getAttribute('toolname') || '').trim() === toolName) {{ targetForm = f; break; }}
  }}
  if (!targetForm) {{
    return {{ ok: false, notFound: true, name: toolName, error: 'WebMCP tool not found: ' + toolName }};
  }}
  const filled = [];
  for (const el of Array.from(targetForm.elements || [])) {{
    if (!el || el.disabled) continue;
    const fieldName = (el.getAttribute('toolparamtitle') || el.getAttribute('name') || '').trim();
    if (!fieldName || !Object.prototype.hasOwnProperty.call(obj, fieldName)) continue;
    const val = obj[fieldName];
    const type = (el.getAttribute('type') || '').toLowerCase();
    if (type === 'checkbox') {{
      el.checked = Boolean(val);
    }} else if (type === 'radio') {{
      if (String(el.value) !== String(val)) continue;
      el.checked = true;
    }} else {{
      el.value = val == null ? '' : String(val);
    }}
    el.dispatchEvent(new Event('input', {{ bubbles: true }}));
    el.dispatchEvent(new Event('change', {{ bubbles: true }}));
    if (!filled.includes(fieldName)) filled.push(fieldName);
  }}
  const autoSubmit = targetForm.hasAttribute('toolautosubmit');
  let submitted = false;
  if (autoSubmit) {{
    if (typeof targetForm.requestSubmit === 'function') {{
      targetForm.requestSubmit();
    }} else {{
      targetForm.dispatchEvent(new Event('submit', {{ bubbles: true, cancelable: true }}));
    }}
    submitted = true;
  }}
  return {{ ok: true, kind: 'declarative', name: toolName, filled, submitted }};
}})();"#,
        name = name_json,
        args = args_json
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn webmcp_scripts_are_well_formed() {
        assert!(BOOTSTRAP_JS.contains("navigator.modelContext"));
        assert!(BOOTSTRAP_JS.contains("registerTool"));
        assert!(DISCOVER_JS.contains("form[toolname]"));
        let js = invoke_js("search_docs", &serde_json::json!({ "query": "webkit" }));
        assert!(js.contains("\"search_docs\""));
        assert!(js.contains("\"webkit\""));
    }
}
