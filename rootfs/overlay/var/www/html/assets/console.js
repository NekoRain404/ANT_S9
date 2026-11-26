(() => {
  'use strict';
  const $ = id => document.getElementById(id);
  const samples = {memory: [], load: []};
  const ledIds = {
    's9:red:status': {button: 'hw-red', text: 'hw-red-state', preview: 'preview-red', label: 'preview-red-label'},
    's9:green:status': {button: 'hw-green', text: 'hw-green-state', preview: 'preview-green', label: 'preview-green-label'},
    's9:green:d2': {button: 'hw-d2', text: 'hw-d2-state', preview: 'preview-d2', label: 'preview-d2-label'}
  };
  let toastTimer;
  function toast(message, error=false) {
    const el = $('toast'); el.textContent = message; el.classList.toggle('error', error); el.classList.add('show');
    clearTimeout(toastTimer); toastTimer = setTimeout(() => el.classList.remove('show'), 2600);
  }
  function stateTag(id, text, kind) { const el = $(id); el.textContent = text; el.className = `state-tag state-${kind}`; }
  function duration(sec) {
    sec = Math.max(0, Math.floor(Number(sec) || 0)); const d=Math.floor(sec/86400), h=Math.floor(sec%86400/3600), m=Math.floor(sec%3600/60);
    return `${d ? `${d}天 ` : ''}${h}小时 ${m}分`;
  }
  function spark(pathId, areaId, data, max) {
    const w=300,h=40,pad=3; const points=data.map((v,i)=>`${data.length < 2 ? w : i*w/(data.length-1)},${h-pad-Math.min(1,Math.max(0,v/max))*(h-pad*2)}`);
    const d=points.length ? `M${points.join(' L')}` : '';
    $(pathId).setAttribute('d',d);
    if(areaId) $(areaId).setAttribute('d',points.length ? `${d} L${w},${h} L0,${h} Z` : '');
  }
  function memoryChart(data, total) {
    const w=720,h=156,pad=7; const points=data.map((v,i)=>`${data.length<2?w:i*w/(data.length-1)},${h-pad-Math.min(1,Math.max(0,v/total))*(h-pad*2)}`);
    const d=points.length ? `M${points.join(' L')}` : '';
    $('memory-line').setAttribute('d',d);
    $('memory-area').setAttribute('d',points.length ? `${d} L${w},${h} L0,${h} Z` : '');
  }
  function setLed(name, value) {
    const ids=ledIds[name], on=value===1;
    if(!ids) return;
    const btn=document.querySelector(`.toggle[data-led="${name}"]`);
    if(btn) btn.setAttribute('aria-pressed', String(on));
    const preview=$(ids.preview); preview.classList.toggle('on',on);
    $(ids.label).textContent=value<0?'不可用':on?'已点亮':'已关闭';
    $(ids.text).textContent=value<0?'LED 节点不可用':on?'当前：点亮':'当前：关闭';
    $(ids.button).classList.toggle('on',on);
  }
  function setOnline(ok) {
    $('connection-dot').classList.toggle('offline',!ok);
    $('connection-label').textContent=ok?'设备在线':'连接中断';
    $('side-state').textContent=ok?'NAND · 正常运行':'等待设备连接';
    document.querySelector('.connection').classList.toggle('offline',!ok);
  }
  async function refresh() {
    try {
      const response=await fetch('/api/status',{cache:'no-store',headers:{Accept:'application/json'}});
      if(!response.ok) throw new Error(`HTTP ${response.status}`);
      const d=await response.json();
      setOnline(true);
      const mem=d.memory||{}, total=Number(mem.total_kb)||0, available=Number(mem.available_kb)||0, used=Math.max(0,total-available), pct=total?Math.round(used*100/total):0;
      $('board-name').textContent=d.board||'Antminer S9'; $('hero-version').textContent=`Debian ${d.debian||'--'} · Linux ${d.kernel||'--'}`;
      $('uptime').textContent=duration(d.uptime_seconds); $('memory-used').textContent=total?`${Math.round(used/1024)} MiB`:'--';
      $('memory-total').textContent=total?`/ ${Math.round(total/1024)} MiB`:'/ -- MiB'; $('memory-available').textContent=total?`${Math.round(available/1024)} MiB`:'--';
      $('memory-percent').textContent=total?`${pct}%`:'--'; $('memory-bar').style.width=`${Math.min(100,pct)}%`;
      const load=String(d.load||'--').split(/[ ,]/)[0]; $('load-value').textContent=load; $('load-small').textContent=load;
      $('cpu-value').textContent=d.kernel?`Linux ${d.kernel}`:'ARM Cortex-A9';
      const net=d.network||{}; const up=net.state==='up'; $('network-ip').textContent=net.ipv4|| (up?'已连接':'未连接'); $('network-iface').textContent=net.interface||'end0';
      $('network-speed').textContent=Number(net.speed_mbps)>0?`${net.speed_mbps} Mbps`:'速率未知'; $('mac-address').textContent=net.mac||'--'; stateTag('network-tag',up?'已连接':'离线',up?'ok':'warn');
      const mounted=Number(d.nand?.mtd)===1; $('nand-state').textContent=mounted?'UBIFS 已挂载':'未检测到根卷'; $('nand-mtd').textContent=mounted?'mtd1':'不可用'; stateTag('nand-tag',mounted?'健康':'异常',mounted?'ok':'warn');
      $('footer-debian').textContent=d.debian||'--'; $('footer-kernel').textContent=`Linux ${d.kernel||'--'}`;
      $('diag-board').textContent=d.board||'ANT S9'; $('diag-debian').textContent=d.debian||'--'; $('diag-kernel').textContent=d.kernel||'--'; $('diag-uptime').textContent=duration(d.uptime_seconds); $('diag-load').textContent=d.load||'--';
      $('diag-interface').textContent=net.interface||'--'; $('diag-ip').textContent=net.ipv4||'未分配'; $('diag-link').textContent=`${net.state||'unknown'} · ${Number(net.speed_mbps)>0?`${net.speed_mbps} Mbps`:'速率未知'}`; $('diag-mac').textContent=net.mac||'--'; $('diag-mtd').textContent=mounted?'mtd1':'不可用';
      for(const [name, ids] of Object.entries(ledIds)) setLed(name,Number(d.leds?.[name] ?? -1));
      if(total) { samples.memory.push(available/1024); samples.memory=samples.memory.slice(-20); memoryChart(samples.memory,total/1024); }
      const loadN=parseFloat(load); if(Number.isFinite(loadN)){samples.load.push(loadN);samples.load=samples.load.slice(-20);spark('load-line','load-area',samples.load,2);}
      $('snapshot').innerHTML=`<div class="snapshot-item">运行时间<b>${duration(d.uptime_seconds)}</b></div><div class="snapshot-item">可用内存<b>${Math.round(available/1024)} / ${Math.round(total/1024)} MiB</b></div><div class="snapshot-item">网络<b>${net.state==='up'?'已连接':'离线'} · ${net.interface||'--'}</b></div><div class="snapshot-item">NAND 根卷<b>${mounted?'UBIFS · mtd1':'未挂载'}</b></div><div class="snapshot-item">系统负载<b>${d.load||'--'}</b></div>`;
      $('last-updated').textContent=new Date().toLocaleTimeString('zh-CN',{hour12:false});
    } catch(err) { setOnline(false); $('last-updated').textContent='连接失败'; }
  }
  async function toggleLed(button) {
    const name=button.dataset.led, next=button.getAttribute('aria-pressed')!=='true'?1:0;
    button.disabled=true;
    try {
      const res=await fetch('/api/led',{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({led:name,state:next})});
      const data=await res.json(); if(!res.ok||!data.ok) throw new Error(data.error||'操作失败');
      setLed(name,next); toast(`${name} 已${next?'点亮':'关闭'}`); refresh();
    } catch(err) { toast(`LED 控制失败：${err.message}`,true); }
    finally { button.disabled=false; }
  }
  function navigate(page) {
    if(!['overview','hardware','diagnostics'].includes(page)) page='overview';
    document.querySelectorAll('.page').forEach(e=>e.classList.toggle('active',e.id===`page-${page}`));
    document.querySelectorAll('.nav-link').forEach(e=>e.classList.toggle('active',e.dataset.page===page));
    const labels={overview:'运行总览',hardware:'硬件面板',diagnostics:'诊断信息'};
    $('crumb-title').textContent=labels[page];
  }
  document.querySelectorAll('[data-page]').forEach(a=>a.addEventListener('click',e=>{e.preventDefault();const p=a.dataset.page;history.replaceState(null,'',`#${p}`);navigate(p);}));
  document.querySelectorAll('.toggle').forEach(b=>b.addEventListener('click',()=>toggleLed(b)));
  $('refresh-button').addEventListener('click',refresh); $('refresh-main').addEventListener('click',refresh);
  $('copy-diagnostics').addEventListener('click',async()=>{
    const text=[`ANT S9 · ${$('diag-debian').textContent}`,`Kernel: ${$('diag-kernel').textContent}`,`Uptime: ${$('diag-uptime').textContent}`,`Network: ${$('diag-interface').textContent} · ${$('diag-link').textContent} · ${$('diag-mac').textContent}`,`NAND: ${$('diag-mtd').textContent}`].join('\n');
    try {
      if (navigator.clipboard) {
        await navigator.clipboard.writeText(text);
      } else {
        const field = document.createElement('textarea');
        field.value = text;
        field.readOnly = true;
        field.style.position = 'fixed';
        field.style.opacity = '0';
        document.body.append(field);
        field.select();
        try {
          if (!document.execCommand('copy')) throw new Error('copy unavailable');
        } finally {
          field.remove();
          $('copy-diagnostics').focus();
        }
      }
      toast('诊断摘要已复制');
    } catch {
      toast('浏览器未授权剪贴板访问',true);
    }
  });
  setInterval(()=>{$('clock').textContent=new Date().toLocaleTimeString('zh-CN',{hour12:false});},1000);
  navigate(location.hash.slice(1)); refresh(); setInterval(refresh,3000);
})();
