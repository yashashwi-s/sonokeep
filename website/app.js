(()=>{
"use strict";
const K="sonokeep-theme",r=document.documentElement,mm=window.matchMedia;
const dq=mm&&mm("(prefers-color-scheme: dark)"),rm=mm&&mm("(prefers-reduced-motion: reduce)");
const $=(s,c=document)=>c.querySelectorAll(s),id=x=>document.getElementById(x);
const cur=()=>{const a=r.getAttribute("data-theme");return a==="dark"||a==="light"?a:(dq&&dq.matches?"dark":"light");};
const sync=()=>{
  const t=cur(),d=t==="dark",ex=r.getAttribute("data-theme");
  $("[data-theme-toggle]").forEach(e=>e.setAttribute("aria-pressed",d?"true":"false"));
  $("[data-theme-choice]").forEach(e=>e.setAttribute("aria-checked",e.dataset.themeChoice===t?"true":"false"));
  $('meta[name="theme-color"]').forEach(m=>m.setAttribute("content",(ex?d:(m.getAttribute("media")||"").includes("dark"))?"#111214":"#ffffff"));
  [[".shot-dark",d],[".shot-light",!d]].forEach(([q,on])=>{
    const e=document.querySelector(q);
    if(e)on?(e.removeAttribute("loading"),e.setAttribute("fetchpriority","high")):(e.setAttribute("loading","lazy"),e.removeAttribute("fetchpriority"));
  });
};
const setTheme=n=>{r.setAttribute("data-theme",n);try{localStorage.setItem(K,n);}catch{}sync();};

document.addEventListener("DOMContentLoaded",()=>{
  $("[data-theme-toggle]").forEach(e=>e.addEventListener("click",()=>setTheme(cur()==="dark"?"light":"dark")));
  $("[data-theme-choice]").forEach(e=>e.addEventListener("click",()=>setTheme(e.dataset.themeChoice)));
  if(dq&&dq.addEventListener)dq.addEventListener("change",sync);
  sync();
  const sc=()=>r.classList.toggle("is-scrolled",scrollY>8);
  sc();addEventListener("scroll",sc,{passive:true});

  const b=id("mobile-menu-toggle"),n=id("mobile-drawer");
  if(b&&n){
    b.addEventListener("click",()=>b.setAttribute("aria-expanded",n.classList.toggle("is-open")?"true":"false"));
    n.addEventListener("click",e=>{if(e.target.tagName==="A"){n.classList.remove("is-open");b.setAttribute("aria-expanded","false");}});
  }

  const tl=document.querySelector("[data-mode-tabs]");
  if(tl){
    const tabs=[...$('[role="tab"]',tl)];
    const pick=(tab,f)=>{
      tabs.forEach(t=>{
        const on=t===tab;
        t.setAttribute("aria-selected",on?"true":"false");
        t.setAttribute("tabindex",on?"0":"-1");
        const p=id(t.getAttribute("aria-controls"));
        if(p)p.hidden=!on;
      });
      if(f)tab.focus();
    };
    tl.addEventListener("click",e=>{const t=e.target.closest('[role="tab"]');if(t)pick(t,false);});
    tl.addEventListener("keydown",e=>{
      const i=tabs.indexOf(document.activeElement);if(i<0)return;
      const m={ArrowRight:(i+1)%tabs.length,ArrowLeft:(i-1+tabs.length)%tabs.length,Home:0,End:tabs.length-1};
      if(e.key in m){e.preventDefault();pick(tabs[m[e.key]],true);}
    });
  }

  const ns=$(".reveal");
  if(ns.length&&!(rm&&rm.matches)&&"IntersectionObserver"in window){
    addEventListener("scroll",()=>{
      r.classList.add("js-reveal");
      const io=new IntersectionObserver(es=>es.forEach(en=>{
        if(en.isIntersecting){en.target.classList.remove("is-below");io.unobserve(en.target);}
      }),{rootMargin:"0px 0px -24px 0px",threshold:.01});
      ns.forEach(el=>{if(el.getBoundingClientRect().top>innerHeight){el.classList.add("is-below");io.observe(el);}});
    },{once:true,passive:true});
  }
});
})();
