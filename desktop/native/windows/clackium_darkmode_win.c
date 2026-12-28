/* SPDX-License-Identifier: Apache-2.0
 *
 * clackium_darkmode_win.c - Incremental, frame-budgeted Smart Dark Mode for Windows WebView2.
 */
#include "clackium_win_internal.h"

WCHAR *ck_darkmode_build_user_script_w(int global_enabled,
                                       char **disabled_hosts, int disabled_count)
{
    CKBuf b;
    int i;
    int emitted = 0;
    WCHAR *wide;

    ck_buf_init(&b);
    ck_buf_appendf(&b,
        "(function(){'use strict';try{"
        "if(window.__ckDarkModeInit)return;window.__ckDarkModeInit=true;"
        "var enabled=%s;var D=[",
        global_enabled ? "true" : "false");
    for (i = 0; disabled_hosts && i < disabled_count; i++) {
        if (!disabled_hosts[i] || !*disabled_hosts[i]) continue;
        if (emitted++ > 0) ck_buf_append_char(&b, ',');
        ck_buf_append_json_str(&b, disabled_hosts[i]);
    }
    ck_buf_append(&b,
        "];"
        "var host=(location.hostname||'').toLowerCase().replace(/^www\\./,'');"
        "var siteOff=D.some(function(s){"
        "  var d=s.toLowerCase().replace(/^\\*\\./,'');"
        "  return d && (host===d || host.endsWith('.'+d));"
        "});"
        "var STYLE_ID='__ck-smart-dark-css', ATTR='data-ck-dark';"
        "var THEME_ATTRS=['class','theme','dark','data-dark','data-theme','data-bs-theme','data-color-mode','data-color-scheme'];"
        "var active=false, rafId=0, checkTimer=0, queue=[], head=0, seen=new WeakSet(), probe;"
        "var linear=function(v){v/=255;return v<=0.04045?v/12.92:Math.pow((v+0.055)/1.055,2.4);};"
        "var parseLum=function(c){"
        "  if(!c||c==='transparent'||c==='rgba(0, 0, 0, 0)')return -1;"
        "  var m=c.match(/^rgba?\\(([\\d.]+),\\s*([\\d.]+),\\s*([\\d.]+)(?:,\\s*([\\d.]+))?\\)$/);"
        "  if(!m){"
        "    probe=probe||document.createElement('canvas').getContext('2d',{willReadFrequently:true});"
        "    if(!probe)return -1;"
        "    probe.clearRect(0,0,1,1);probe.fillStyle='transparent';probe.fillStyle=c;probe.fillRect(0,0,1,1);"
        "    var d=probe.getImageData(0,0,1,1).data;"
        "    m=[null,d[0],d[1],d[2],d[3]/255];"
        "  }"
        "  if(m[4]!==undefined && +m[4]<0.15)return -1;"
        "  return 0.2126*linear(+m[1])+0.7152*linear(+m[2])+0.0722*linear(+m[3]);"
        "};"
        "var isNativeDark=function(){"
        "  var bg=parseLum(getComputedStyle(document.body).backgroundColor);"
        "  if(bg<0)bg=parseLum(getComputedStyle(document.documentElement).backgroundColor);"
        "  return bg>=0&&bg<0.10;"
        "};"
        "var styleText='html[data-ck-dark=\"1\"]{color-scheme:dark!important;background-color:#121418!important;color:#e6e9ef!important;}'"
        "+'html[data-ck-dark=\"1\"] body{background-color:#121418!important;color:#e6e9ef!important;}'"
        "+':where(html[data-ck-dark=\"1\"]) a:not(:where([role=\"button\"],button a)){color:#7cb7ff;}'"
        "+'html[data-ck-dark=\"1\"] :is(input,textarea,select){background-color:#1c2029!important;color:#edf0f6!important;border-color:#343b49!important;}'"
        "+'html[data-ck-dark=\"1\"] [data-ck-surface=\"light\"]{background-color:#1a1e26!important;color:#e6e9ef!important;border-color:#2e3442!important;}'"
        "+'html[data-ck-dark=\"1\"] [data-ck-text=\"dark\"]{color:#e6e9ef!important;}';"
        "var ensureStyle=function(){"
        "  if(document.getElementById(STYLE_ID))return;"
        "  var s=document.createElement('style');s.id=STYLE_ID;s.textContent=styleText;"
        "  (document.head||document.documentElement).appendChild(s);"
        "};");
    ck_buf_append(&b,
        "var processNode=function(el){"
        "  if(seen.has(el)||!el.isConnected)return;"
        "  seen.add(el);"
        "  if(el.isContentEditable||el.namespaceURI!=='http://www.w3.org/1999/xhtml'||/^(IMG|VIDEO|CANVAS|IFRAME|SCRIPT|STYLE)$/.test(el.tagName))return;"
        "  var cs=getComputedStyle(el);"
        "  if(cs.backgroundImage && cs.backgroundImage!=='none')return;"
        "  var bg=parseLum(cs.backgroundColor), fg=parseLum(cs.color);"
        "  if(bg>0.55)el.setAttribute('data-ck-surface','light');"
        "  if(fg>=0&&fg<0.15&&(bg<0.2||bg>0.55))el.setAttribute('data-ck-text','dark');"
        "};"
        "var pump=function(){"
        "  rafId=0;"
        "  var end=performance.now()+4;"
        "  while(active&&head<queue.length&&performance.now()<end){"
        "    var work=queue[head];"
        "    if(!work.root.isConnected){queue[head++]=null;continue;}"
        "    if(!work.walker){"
        "      work.walker=document.createTreeWalker(work.root,NodeFilter.SHOW_ELEMENT);"
        "      processNode(work.root);"
        "    }else{"
        "      var el=work.walker.nextNode();"
        "      if(!el){queue[head++]=null;continue;}"
        "      processNode(el);"
        "    }"
        "  }"
        "  if(head===queue.length){queue.length=0;head=0;}"
        "  else if(active)rafId=requestAnimationFrame(pump);"
        "};"
        "var enqueueTree=function(root){"
        "  if(!root||root.nodeType!==1)return;"
        "  queue.push({root:root,walker:null});"
        "  if(!rafId)rafId=requestAnimationFrame(pump);"
        "};"
        "var clearTheme=function(){"
        "  active=false;"
        "  if(rafId)cancelAnimationFrame(rafId);"
        "  rafId=0;queue.length=0;head=0;seen=new WeakSet();"
        "  if(document.documentElement)document.documentElement.removeAttribute(ATTR);"
        "  var s=document.getElementById(STYLE_ID);"
        "  if(s)s.remove();"
        "  document.querySelectorAll('[data-ck-surface],[data-ck-text],[data-ck-seen]').forEach(function(el){"
        "    el.removeAttribute('data-ck-surface');el.removeAttribute('data-ck-text');el.removeAttribute('data-ck-seen');"
        "  });"
        "};");
    ck_buf_append(&b,
        "var recheck=function(){"
        "  clearTimeout(checkTimer);checkTimer=setTimeout(apply,60);"
        "};"
        "var onLoad=function(e){"
        "  if(e.target.tagName==='LINK'&&/stylesheet/i.test(e.target.rel||''))recheck();"
        "};"
        "var mo=new MutationObserver(function(muts){"
        "  for(var m of muts){"
        "    if(m.type==='attributes'){recheck();continue;}"
        "    for(var n of m.addedNodes){"
        "      if(n.nodeType!==1)continue;"
        "      if(n.tagName==='STYLE')recheck();"
        "      else if(active)enqueueTree(n);"
        "    }"
        "  }"
        "});"
        "var apply=function(){"
        "  clearTimeout(checkTimer);"
        "  mo.disconnect();"
        "  document.removeEventListener('load',onLoad,true);"
        /* Read the page's colors without our own background overrides. */
        "  if(active)clearTheme();"
        "  if(!enabled||siteOff||!document.body)return;"
        "  if(!isNativeDark()){"
        "    active=true;ensureStyle();"
        "    document.documentElement.setAttribute(ATTR,'1');"
        "    enqueueTree(document.body);"
        "  }"
        "  document.addEventListener('load',onLoad,true);"
        "  var opts={attributes:true,attributeFilter:THEME_ATTRS};"
        "  mo.observe(document.documentElement,opts);mo.observe(document.body,opts);"
        "  mo.observe(document,{childList:true,subtree:true});"
        "};"
        "window.__ckDarkModeSet=function(on,disableSite){"
        "  if(typeof disableSite==='boolean')siteOff=disableSite;"
        "  enabled=!!on;apply();"
        "};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',apply,{once:true});else apply();"
        "}catch(_){}})();");

    wide = ck_utf8_to_wide(b.data ? b.data : "");
    ck_buf_free(&b);
    return wide;
}

WCHAR *ck_darkmode_toggle_script_w(int enabled)
{
    return ck_utf8_to_wide(
        enabled
            ? "if(window.__ckDarkModeSet)window.__ckDarkModeSet(true,false);"
            : "if(window.__ckDarkModeSet)window.__ckDarkModeSet(false);");
}
