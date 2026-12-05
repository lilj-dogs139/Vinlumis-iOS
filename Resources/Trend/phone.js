/* Layout adapter only. SlowTrend's calculation and SVG curves are unchanged. */
(() => {
  'use strict';
  const node=(tag,cls,text)=>{const n=document.createElement(tag);if(cls)n.className=cls;if(text!==undefined)n.textContent=text;return n;};
  const svgNode=(tag,attrs={},text)=>{const n=document.createElementNS('http://www.w3.org/2000/svg',tag);Object.entries(attrs).forEach(([k,v])=>n.setAttribute(k,v));if(text!==undefined)n.textContent=text;return n;};
  const clock=(ms,day=false,seconds=false)=>{if(!Number.isFinite(ms))return '未知';const d=new Date(ms+8*3600000),p=n=>String(n).padStart(2,'0');return(day?`${p(d.getUTCMonth()+1)}/${p(d.getUTCDate())} `:'')+`${p(d.getUTCHours())}:${p(d.getUTCMinutes())}`+(seconds?`:${p(d.getUTCSeconds())}`:'');};
  const decimal=(v,d=1)=>Number.isFinite(v)?v.toLocaleString('zh-CN',{minimumFractionDigits:d,maximumFractionDigits:d}):'—';
  const post=(name,value)=>window.webkit?.messageHandlers[name]?.postMessage(value);
  function timeCursor(svg,{x,top,bottom,start,end}) {
    const host=svg.parentElement;host.classList.add('chart-cursor-host');
    const line=svgNode('line',{y1:top,y2:bottom,class:'cursor',visibility:'hidden'}),label=node('output','chart-cursor-time');label.hidden=true;svg.append(line);host.append(label);
    return t=>{const visible=Number.isFinite(t)&&t>=start&&t<=end;line.setAttribute('visibility',visible?'visible':'hidden');label.hidden=!visible;if(!visible)return;
      line.setAttribute('x1',x(t));line.setAttribute('x2',x(t));label.textContent=clock(t,true,true);
      const width=host.clientWidth,local=x(t)/svg.viewBox.baseVal.width*width;label.style.left=`${Math.max(4,Math.min(width-label.offsetWidth-4,local-label.offsetWidth/2))}px`;label.style.top='0px';};
  }
  let data=null,hours=6,selectedTime=null,phaseIndex=-1,helpOpen=false;
  function adapt(card) {
    const intro=card.querySelector('h4 + p'),toolbar=card.querySelector('.trend-controls');
    card.querySelector('h4').remove();
    card.querySelector('.outline-button').remove();
    // Keep the shared renderer's live explanation nodes, but put them behind ⓘ.
    const help=node('section','phone-help'),info=node('button','trend-info','ⓘ');
    help.id='trend-help';help.hidden=!helpOpen;
    info.type='button';info.setAttribute('aria-label','图表说明');info.setAttribute('aria-controls',help.id);
    info.setAttribute('aria-expanded',String(helpOpen));
    info.onclick=()=>{helpOpen=!helpOpen;help.hidden=!helpOpen;info.setAttribute('aria-expanded',String(helpOpen));};
    toolbar.querySelector('label').firstChild.textContent='平滑 ';
    const toggleLabel=toolbar.querySelector('.check');toggleLabel.lastChild.textContent='温湿度调整';
    toolbar.append(info);toolbar.after(help);
    const fullReadout=card.querySelector('.trend-readout'),values=node('div','phone-values');values.hidden=true;
    fullReadout.before(values);
    help.append(node('h4','','图表说明'),intro,card.querySelector('.trend-fit-status'),
      card.querySelector('.trend-legend'),fullReadout,card.querySelector('.trend-stage-note'));
    const referenceNote=card.querySelector('.trend-reference-note');
    if(referenceNote)help.insertBefore(referenceNote,intro.nextSibling);
    const details=card.querySelector('.trend-details');details.open=true;
    const summary=details.querySelector('summary');summary.hidden=true;summary.after(node('h4','','拟合依据与限制'));help.append(details);
    help.append(node('p','caption','日期和时间均为北京时间。轻点曲线可查看对应时刻的数据。'));
    fullReadout.textContent='轻点曲线查看原始响应、慢趋势及调整状态。';
    function compactValues(){
      const parts=fullReadout.textContent.split(' · ');
      values.hidden=!(parts.length>=3&&parts[1].startsWith('原始 ')&&parts[2].startsWith('慢趋势 '));
      if(!values.hidden)values.replaceChildren(node('span','',parts[1]),node('span','',parts[2].replace('慢趋势 ','趋势 ')));
    }
    const valueObserver=new MutationObserver(compactValues);valueObserver.observe(fullReadout,{childList:true,subtree:true,characterData:true});
    const host=card.querySelector('.trend-phases'),readout=node('p','phase-readout'),controls=node('div','phase-controls');
    const prev=node('button','','‹'),position=node('span'),next=node('button','','›');prev.setAttribute('aria-label','上一段');next.setAttribute('aria-label','下一段');controls.append(prev,position,next);host.after(readout,controls);
    function select(index,scroll=true) {
      const chips=[...host.children];if(!chips.length){readout.textContent='已有采样保留，尚无可描述阶段。';controls.hidden=true;return;}
      controls.hidden=false;phaseIndex=Math.max(0,Math.min(chips.length-1,index));
      chips.forEach((chip,i)=>chip.setAttribute('aria-pressed',String(i===phaseIndex)));
      readout.textContent=[...chips[phaseIndex].children].map(n=>n.textContent).join('\n');position.textContent=`${phaseIndex+1} / ${chips.length}`;position.setAttribute('aria-label',`第 ${phaseIndex+1} 段，共 ${chips.length} 段`);prev.disabled=phaseIndex===0;next.disabled=phaseIndex===chips.length-1;
      if(scroll)host.scrollLeft=Math.max(0,chips[phaseIndex].offsetLeft-host.offsetLeft-host.clientWidth/2+chips[phaseIndex].clientWidth/2);
    }
    function prepare(){[...host.children].forEach((chip,i)=>{chip.setAttribute('role','button');chip.tabIndex=0;chip.setAttribute('aria-label',[...chip.children].map(n=>n.textContent).join(' '));chip.onclick=()=>select(i);chip.onkeydown=e=>{if(e.key==='Enter'||e.key===' '){e.preventDefault();select(i);}};});select(phaseIndex<0?host.children.length-1:phaseIndex);}
    prev.onclick=()=>select(phaseIndex-1);next.onclick=()=>select(phaseIndex+1);prepare();
    const observer=new MutationObserver(()=>{if(!card.isConnected){observer.disconnect();return;}prepare();});observer.observe(host,{childList:true});
    return ()=>{observer.disconnect();valueObserver.disconnect();};
  }
  let dispose=null;
  function render() {
    if(!data)return;dispose?.();const parent=document.querySelector('#trend');parent.replaceChildren();
    const end=data.endedAt?Math.min(data.generatedAt,data.endedAt):data.generatedAt,start=end-hours*3600000;
    const sameDay=Math.floor((start+8*3600000)/86400000)===Math.floor((end+8*3600000)/86400000);
    document.querySelector('#range').textContent=`${clock(start,true)} — ${clock(end,!sameDay)}`;
    const linked=[],onTime=t=>{selectedTime=t;linked.forEach(fn=>fn(t));};
    SlowTrend.render({ctx:{data:{generated_at_ms:data.generatedAt},helpers:{node,svgNode,clock,timeCursor,decimal}},parent,
      points:SlowTrend.fromActivity(data.points),start,end,linked,onTime,label:data.number,scope:`activity-${data.number}`});
    dispose=adapt(parent.firstElementChild);
    if(selectedTime!==null&&selectedTime>=start&&selectedTime<=end)onTime(selectedTime);
  }
  window.receiveTrend=(json,newHours)=>{data=JSON.parse(json);hours=[2,4,6,8,10,12,24].includes(newHours)?newHours:6;render();};
  // Body content height can shrink again after collapsing the fitting details.
  // document.scrollHeight is floored by the WKWebView viewport and would leave a gap.
  new ResizeObserver(()=>post('trendHeight',Math.ceil(document.body.getBoundingClientRect().height))).observe(document.body);
})();
