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
    WCHAR *wide;

    ck_buf_init(&b);
    ck_buf_appendf(&b,
        "(function(){'use strict';try{"
        "if(window.__ckDarkModeInit)return;window.__ckDarkModeInit=true;"
        "var enabled=%s;var D=[",
        global_enabled ? "true" : "false");
    for (i = 0; i < disabled_count; i++) {
        if (!disabled_hosts[i] || !*disabled_hosts[i]) continue;
        if (i > 0) ck_buf_append_char(&b, ',');
        ck_buf_append_json_str(&b, disabled_hosts[i]);
    }
    ck_buf_append(&b,
        "];"
        "var host=(location.hostname||'').toLowerCase().replace(/^www\\./,'');"
        "var siteOff=false;"
        "for(var i=0;i<D.length;i++){if(host===D[i]||host.endsWith('.'+D[i])){siteOff=true;break;}}"
        "var STYLE_ID='__ck-smart-dark-css';"
        "var ATTR='data-ck-dark';"
        "var parseLum=function(c){"
        "if(!c||c==='transparent'||c==='rgba(0, 0, 0, 0)')return -1;"
        "var m=c.match(/rgba?\\((\\d+),\\s*(\\d+),\\s*(\\d+)(?:,\\s*([0-9.]+))?\\)/);"
        "if(!m)return -1;if(m[4]!==undefined&&parseFloat(m[4])<0.15)return -1;"
        "return (0.2126*+m[1]+0.7152*+m[2]+0.0722*+m[3])/255;};"
        "var isNativeDark=function(){"
        "try{"
        "var meta=document.querySelector('meta[name=\"color-scheme\"]');"
        "if(meta&&/\\bdark\\b/i.test(meta.content||'')&&!/^light$/i.test((meta.content||'').trim())){"
        "var bl=parseLum(getComputedStyle(document.body||document.documentElement).backgroundColor);"
        "if(bl>=0&&bl<0.35)return true;}"
        "var r=document.documentElement,bd=document.body;"
        "var rl=r?parseLum(getComputedStyle(r).backgroundColor):-1;"
        "var bl2=bd?parseLum(getComputedStyle(bd).backgroundColor):-1;"
        "var bg=bl2>=0?bl2:rl;"
        "if(bg>=0&&bg<0.32)return true;"
        "}catch(_){}return false;};"
        "var queue=[];var rafId=0;var mo=null;var active=false;"
        "var styleText='html[data-ck-dark=\"1\"]{color-scheme:dark!important;background:#121418!important;color:#e6e9ef!important;}'"
        "+'html[data-ck-dark=\"1\"] body{background:#121418!important;color:#e6e9ef!important;}'"
        "+'html[data-ck-dark=\"1\"] a{color:#7cb7ff!important;}'"
        "+'html[data-ck-dark=\"1\"] input,html[data-ck-dark=\"1\"] textarea,html[data-ck-dark=\"1\"] select{background:#1c2029!important;color:#edf0f6!important;border-color:#343b49!important;}'"
        "+'html[data-ck-dark=\"1\"] [data-ck-surface=\"light\"]{background-color:#1a1e26!important;color:#e6e9ef!important;border-color:#2e3442!important;}'"
        "+'html[data-ck-dark=\"1\"] [data-ck-text=\"dark\"]{color:#e6e9ef!important;}'"
        "+'html[data-ck-dark=\"1\"] img,html[data-ck-dark=\"1\"] video,html[data-ck-dark=\"1\"] canvas,html[data-ck-dark=\"1\"] picture{filter:none!important;}';"
        "var ensureStyle=function(){"
        "if(document.getElementById(STYLE_ID))return;"
        "var s=document.createElement('style');s.id=STYLE_ID;s.textContent=styleText;"
        "(document.head||document.documentElement).appendChild(s);};"
        "var processNode=function(el){"
        "if(!el||el.nodeType!==1||el.dataset.ckSeen==='1')return;"
        "var tag=el.tagName;"
        "if(tag==='IMG'||tag==='VIDEO'||tag==='CANVAS'||tag==='SVG'||tag==='IFRAME'||tag==='SCRIPT'||tag==='STYLE')return;"
        "el.dataset.ckSeen='1';"
        "var cs=getComputedStyle(el);"
        "var bg=parseLum(cs.backgroundColor);"
        "if(bg>0.62&&(!cs.backgroundImage||cs.backgroundImage==='none'))el.setAttribute('data-ck-surface','light');"
        "var fg=parseLum(cs.color);"
        "if(fg>=0&&fg<0.32)el.setAttribute('data-ck-text','dark');};"
        "var pump=function(){"
        "rafId=0;if(!active){queue.length=0;return;}"
        "var t0=performance.now();"
        "while(queue.length&&performance.now()-t0<4.0){"
        "var el=queue.shift();processNode(el);}"
        "if(queue.length)rafId=requestAnimationFrame(pump);};"
        "var enqueueTree=function(root){"
        "if(!root||root.nodeType!==1)return;"
        "queue.push(root);"
        "var kids=root.querySelectorAll('div,section,article,main,header,footer,aside,nav,table,tr,td,th,ul,li,p,span,h1,h2,h3,h4,pre,code,blockquote,form,fieldset');"
        "var lim=Math.min(kids.length,450);"
        "for(var j=0;j<lim;j++)queue.push(kids[j]);"
        "if(!rafId)rafId=requestAnimationFrame(pump);};"
        "var apply=function(on){"
        "active=!!on&&!siteOff;"
        "if(!active){"
        "document.documentElement&&document.documentElement.removeAttribute(ATTR);"
        "if(mo){mo.disconnect();mo=null;}queue.length=0;return;}"
        "if(isNativeDark()){"
        "active=false;document.documentElement&&document.documentElement.removeAttribute(ATTR);return;}"
        "ensureStyle();"
        "document.documentElement.setAttribute(ATTR,'1');"
        "if(document.body)enqueueTree(document.body);"
        "if(!mo&&document.body){"
        "mo=new MutationObserver(function(muts){"
        "if(!active)return;"
        "for(var m=0;m<muts.length;m++){var add=muts[m].addedNodes;"
        "for(var k=0;k<add.length;k++){if(add[k].nodeType===1)queue.push(add[k]);}}"
        "if(queue.length&&!rafId)rafId=requestAnimationFrame(pump);});"
        "mo.observe(document.body,{childList:true,subtree:true});}};"
        "window.__ckDarkModeSet=function(on){siteOff=false;apply(!!on);};"
        "var boot=function(){if(enabled&&!siteOff)apply(true);};"
        "if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',boot,{once:true});else boot();"
        "}catch(_){}})();");

    wide = ck_utf8_to_wide(b.data ? b.data : "");
    ck_buf_free(&b);
    return wide;
}

WCHAR *ck_darkmode_toggle_script_w(int enabled)
{
    return ck_utf8_to_wide(
        enabled
            ? "if(window.__ckDarkModeSet)window.__ckDarkModeSet(true);"
            : "if(window.__ckDarkModeSet)window.__ckDarkModeSet(false);");
}
