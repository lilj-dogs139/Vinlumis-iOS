/* Exploratory slow response, never a wine-quality or aroma-class model. */
(() => {
  'use strict';
  const M=60000,finite=Number.isFinite,TREND_WINDOWS=[10,15,30,60,90],DEFAULT_MINUTES=10;
  const mean=a=>a.reduce((s,v)=>s+v,0)/a.length;
  const median=a=>{if(!a.length)return 0;const b=[...a].sort((x,y)=>x-y),i=Math.floor(b.length/2);return b.length%2?b[i]:(b[i-1]+b[i])/2;};
  const mad=a=>{const mid=median(a);return 1.4826*median(a.map(v=>Math.abs(v-mid)));};
  const key=p=>JSON.stringify([p.identity,p.segment_id,p.state,p.comparable_steps,p.response_basis,p.gas_comparable_steps]);
  const valid=p=>finite(p.response)&&finite(p.time_ms)&&finite(p.start_ms)&&finite(p.end_ms)&&p.end_ms>p.start_ms&&!p.blocked;
  function split(points) {
    const sorted=[...points].sort((a,b)=>a.start_ms-b.start_ms),runs=[];let previous=null;
    sorted.forEach((p,i)=>{
      // Ambiguous overlaps are not two independent samples, even across identities.
      if(!valid(p)||(i&&sorted[i-1].end_ms>p.start_ms)||(sorted[i+1]&&sorted[i+1].start_ms<p.end_ms)){previous=null;return;}
      if(!previous||previous.end_ms!==p.start_ms||key(previous)!==key(p))runs.push([]);
      runs.at(-1).push({...p});previous=p;
    });return runs;
  }
  function smooth(points, values, minutes, robust=true) {
    const radius=minutes*M/2,n=points.length;
    // Bottle reports have one complete bucket every five minutes. A ten-minute
    // LOESS neighborhood contains too few centers; use the two actual buckets
    // ending at each point. The first point has no complete ten-minute window.
    if(minutes===10&&points.every((p,i)=>i===0||p.start_ms-points[i-1].start_ms===5*M))
      return values.map((v,i)=>i>0&&finite(v)&&finite(values[i-1])?(v+values[i-1])/2:null);
    let weights=Array(n).fill(1),fitted=values.map(()=>null);
    const neighborhoods=points.map((p,i)=>{
      let a=i,b=i;while(a>0&&p.time_ms-points[a-1].time_ms<radius)a--;
      while(b+1<n&&points[b+1].time_ms-p.time_ms<radius)b++;
      return [a,b];
    });
    for(let iteration=0;iteration<(robust?3:1);iteration++) {
      fitted=points.map((p,i)=>{
        const [a,b]=neighborhoods[i];let s0=0,s1=0,s2=0,t0=0,t1=0,count=0,low=Infinity,high=-Infinity;
        for(let j=a;j<=b;j++) {
          if(!finite(values[j]))continue;
          const x=(points[j].time_ms-p.time_ms)/radius,w=(1-Math.abs(x)**3)**3*weights[j];
          if(w<=1e-10)continue;
          count++;s0+=w;s1+=w*x;s2+=w*x*x;t0+=w*values[j];t1+=w*x*values[j];low=Math.min(low,values[j]);high=Math.max(high,values[j]);
        }
        const det=s0*s2-s1*s1;
        if(count<3||det<=1e-12) {
          // A 15-minute, five-minute-bucket run has only two centers at its
          // edges. Show their local mean as the already-marked provisional end.
          const neighbor=i===0?1:i===n-1?n-2:-1;
          if(minutes===15&&neighbor>=0&&finite(values[i])&&finite(values[neighbor])&&
             Math.abs(points[i].time_ms-points[neighbor].time_ms)<=radius)
            return (values[i]+values[neighbor])/2;
          return null;
        }
        return Math.max(low,Math.min(high,(t0*s2-t1*s1)/det));
      });
      const residuals=values.map((v,i)=>finite(v)&&finite(fitted[i])?v-fitted[i]:null),good=residuals.filter(finite),center=median(good),scale=Math.max(1e-8,mad(good));
      weights=residuals.map(r=>!finite(r)?0:Math.abs(r-center)>=6*scale?0:(1-((r-center)/(6*scale))**2)**2);
    }return fitted;
  }
  function solve(matrix,target) {
    const a=matrix.map((r,i)=>[...r,target[i]]),n=target.length;
    for(let i=0;i<n;i++) {
      let pivot=i;for(let j=i+1;j<n;j++)if(Math.abs(a[j][i])>Math.abs(a[pivot][i]))pivot=j;
      if(Math.abs(a[pivot][i])<1e-10)return null;
      [a[i],a[pivot]]=[a[pivot],a[i]];const v=a[i][i];for(let k=i;k<=n;k++)a[i][k]/=v;
      for(let j=0;j<n;j++)if(j!==i){const f=a[j][i];for(let k=i;k<=n;k++)a[j][k]-=f*a[i][k];}
    }return a.map(r=>r[n]);
  }
  function regression(pairs) {
    const centers=[0,1].map(j=>mean(pairs.map(p=>p.x[j]))),scales=[0,1].map(j=>Math.sqrt(mean(pairs.map(p=>(p.x[j]-centers[j])**2))));
    const active=[0,1].filter(j=>scales[j]>=.01);
    if(!active.length)return null;
    if(active.length===2&&Math.abs(mean(pairs.map(p=>(p.x[0]-centers[0])*(p.x[1]-centers[1])))/(scales[0]*scales[1]))>.98)return null;
    const rows=pairs.map(p=>[1,...active.map(j=>(p.x[j]-centers[j])/scales[j])]);
    let weights=rows.map(()=>1),beta;
    for(let iteration=0;iteration<6;iteration++) {
      const n=active.length+1,matrix=Array.from({length:n},()=>Array(n).fill(0)),target=Array(n).fill(0);
      rows.forEach((r,i)=>r.forEach((x,j)=>{target[j]+=weights[i]*x*pairs[i].y;r.forEach((y,k)=>matrix[j][k]+=weights[i]*x*y);}));
      for(let j=1;j<n;j++)matrix[j][j]+=.1*weights.reduce((s,w)=>s+w,0);
      beta=solve(matrix,target);if(!beta||!beta.every(finite))return null;
      const res=rows.map((r,i)=>pairs[i].y-r.reduce((s,x,j)=>s+x*beta[j],0)),center=median(res),scale=Math.max(1e-9,mad(res));
      weights=res.map(r=>Math.min(1,1.345*scale/Math.max(1e-12,Math.abs(r-center))));
    }
    const coefficients=[0,0];active.forEach((j,i)=>coefficients[j]=beta[i+1]/scales[j]);
    return {coefficients,intercept:beta[0]-coefficients.reduce((s,v,j)=>s+v*centers[j],0),active};
  }
  function environment(points,minutes,enabled) {
    const fallback=(reason,extra={})=>({status:enabled?'unavailable':'off',reason,values:points.map(p=>p.response),...extra});
    if(!enabled)return fallback('未启用温湿度调整');
    if(points.some(p=>!finite(p.sensor_temperature_c)||p.sensor_temperature_c< -40||p.sensor_temperature_c>85||!finite(p.humidity_pct)||p.humidity_pct<0||p.humidity_pct>100))return fallback('本片段温湿度缺测或无效，仅平滑原始响应');
    const duration=points.at(-1).end_ms-points[0].start_ms;
    if(points.length<25||duration<90*M)return fallback('连续片段不足 90 分钟或 25 点，仅平滑原始响应');
    // Remove only the short-timescale environmental component. Long warming
    // trends remain observable; a same-bottle correlation is not calibration.
    const env=['sensor_temperature_c','humidity_pct'].map(k=>{
      const values=points.map(p=>p[k]),slow=smooth(points,values,minutes);
      return values.map((v,i)=>finite(slow[i])?v-slow[i]:null);
    });
    const pairs=[];
    for(let i=1;i<points.length;i++)if(env.every(a=>finite(a[i])&&finite(a[i-1])))pairs.push({i,x:env.map(a=>a[i]-a[i-1]),y:points[i].response-points[i-1].response});
    if(pairs.length<24)return fallback('可比较的温湿度变化不足，仅平滑原始响应');
    const folds=[];
    for(let fold=0;fold<4;fold++) {
      const a=Math.floor(pairs.length*fold/4),b=Math.floor(pairs.length*(fold+1)/4);
      const test=pairs.slice(a,b),train=pairs.filter((_,i)=>i<a-1||i>b);
      const model=regression(train);if(!model)return fallback('温湿度变化不足或过度同步，不能稳定分离');
      const baseline=mean(train.map(p=>p.y));
      const error=mean(test.map(p=>(p.y-model.intercept-model.coefficients.reduce((s,c,j)=>s+c*p.x[j],0))**2));
      const raw=mean(test.map(p=>(p.y-baseline)**2));
      folds.push({gain:raw>1e-12?1-error/raw:0,coefficients:model.coefficients});
    }
    const validation_gain=median(folds.map(f=>f.gain));
    if(validation_gain<.1||folds.filter(f=>f.gain>0).length<3)return fallback('留出时段未稳定改善，仅平滑原始响应',{validation_gain,folds:folds.map(f=>f.gain)});
    if(folds.at(-1).gain<=0)return fallback('最新留出时段调整反而变差，仅平滑原始响应',{validation_gain,folds:folds.map(f=>f.gain)});
    const model=regression(pairs);
    if(!model)return fallback('温湿度系数不稳定，仅平滑原始响应');
    if(model.active.some(j=>{
      const c=folds.map(f=>f.coefficients[j]),mid=median(c);
      return c.some(v=>v*mid<0)||mad(c)>Math.max(Math.abs(mid),.001);
    }))return fallback('不同阶段的温湿度系数不一致，仅平滑原始响应',{validation_gain,folds:folds.map(f=>f.gain)});
    const corrections=points.map((_,i)=>env.every(a=>finite(a[i]))?model.coefficients.reduce((s,c,j)=>s+c*env[j][i],0):0),center=median(corrections);
    const values=points.map((p,i)=>p.response-corrections[i]+center),rawRange=Math.max(...points.map(p=>p.response))-Math.min(...points.map(p=>p.response));
    if(Math.max(...corrections.map(Math.abs))>2*Math.max(rawRange,.01)||Math.max(...values)-Math.min(...values)>2*Math.max(rawRange,.01))return fallback('调整幅度不稳定，仅平滑原始响应',{validation_gain});
    return {status:'ready',reason:'留出时段检查通过，降低温湿度相关的短时波动',values,validation_gain,
      coefficients:{sensor_temperature_c:model.coefficients[0],humidity_pct:model.coefficients[1]},pair_count:pairs.length,
      folds:folds.map(f=>f.gain),method:'blocked-cv-delta-ridge-highpass-v1'};
  }
  function analyze(input,{minutes=DEFAULT_MINUTES,adjust=true}={}) {
    if(!TREND_WINDOWS.includes(minutes))throw new Error('Unsupported trend window');
    const runs=split(input).map((points,id)=>{
      const start=points[0].start_ms,end=points.at(-1).end_ms,phaseMinutes=Math.max(30,minutes);
      const enough=points.length>=6&&end-start>=minutes*M;
      const env=enough?environment(points,minutes,adjust):{status:'unavailable',reason:'片段较短，保留原始点，等待更长的连续记录',values:points.map(p=>p.response)};
      const raw=enough?smooth(points,points.map(p=>p.response),minutes):points.map(()=>null);
      const trend=env.status==='ready'?smooth(points,env.values,minutes):raw;
      const residual=env.values.map((v,i)=>finite(trend[i])?v-trend[i]:null).filter(finite),threshold=Math.max(.006,1.5*mad(residual));
      const output=points.map((p,i)=>({...p,run_id:id,adjusted_response:env.status==='ready'?env.values[i]:null,
        raw_trend:raw[i],trend:trend[i],provisional:p.time_ms<start+minutes*M/2||p.time_ms>end-minutes*M/2}));
      const phases=[];
      for(let a=start;a<end;a+=phaseMinutes*M) {
        const b=Math.min(end,a+phaseMinutes*M),part=output.filter(p=>p.start_ms>=a&&p.end_ms<=b&&finite(p.trend));
        let state='insufficient',delta=null;
        if(b-a>=phaseMinutes*M&&part.length>=6) {
          const size=Math.max(2,Math.floor(part.length/3));delta=median(part.slice(-size).map(p=>p.trend))-median(part.slice(0,size).map(p=>p.trend));
          state=delta>threshold?'rising':delta< -threshold?'falling':'steady';
        }
        phases.push({start_ms:a,end_ms:b,state,delta,threshold,provisional:part.some(p=>p.provisional),run_id:id});
      }
      const {values,...fit}=env;
      return {id,start_ms:start,end_ms:end,points:output,fit,phases};
    });
    return {method:'robust-local-linear-slow-response-v2',window_minutes:minutes,
      phase_window_minutes:Math.max(30,minutes),adjust_requested:adjust,runs,
      interpretation:'Exploratory sensor response; no aroma, quality or best-drinking inference. Gaps are not interpolated. Endpoint estimates and historical fits can change with new data.'};
  }
  function fromActivity(points) {
    const mapped=points.map(p=>{
      const air=finite(p.gas_response_log10),steps=air?p.comparable_steps:p.gas_comparable_steps?.length;
      const value=air?p.gas_response_log10:p.gas_comparable_log10_ohm;
      return {...p,response:value,comparable_steps:steps,response_basis:air?'air_reference':'segment_start',
        blocked:!finite(value)||!finite(steps)||steps<5||!p.complete_cycles};
    });
    // Normalize an uncalibrated run to its own first point; falling resistance
    // remains a rising response. Preserve gaps and zero provenance explicitly.
    return split(mapped).flatMap(run=>{
      if(run[0].response_basis==='air_reference')return run;
      const baseline=run[0].response,at=run[0].time_ms;
      return run.map(p=>({...p,response:baseline-p.response,response_reference_ms:at,response_reference_log10_ohm:baseline}));
    });
  }
  function fromBottle(report) {
    return (report.points||[]).filter(p=>!p.baseline&&p.first_ms>=report.onset_ms).map(p=>({...p,
      start_ms:p.time_ms,end_ms:p.time_ms+5*M,time_ms:(p.first_ms+p.last_ms)/2,response:p.response_log10,
      identity:p.identity||report.identity||[report.observation_id],segment_id:p.reference_id||report.observation_id,state:'bottle',comparable_steps:p.comparable_steps??10,
      blocked:p.cycles<10||p.last_ms-p.first_ms<4*M||(report.gaps||[]).some(g=>g.start_ms<p.last_ms&&g.end_ms>p.first_ms)}));
  }
  const api={analyze,fromActivity,fromBottle,split,smooth,TREND_WINDOWS,DEFAULT_MINUTES};
  if(typeof module!=='undefined')module.exports=api;
  if(typeof document==='undefined')return;
  const preferences=new Map();
  api.render=({ctx,parent,points,start,end,linked,onTime,label,scope})=>{
    const {node,svgNode,clock,timeCursor,decimal}=ctx.helpers;
    const settings=preferences.get(scope)||{minutes:DEFAULT_MINUTES,adjust:true};preferences.set(scope,settings);
    const card=node('section','slow-trend');card.dataset.trendScope=scope;
    card.append(node('h4','','气味慢趋势 · 平滑与温湿度调整'),node('p','caption','按所选时间窗口观察响应方向；细线保留原始变化。阶段描述传感器响应，不代表酒质好坏。'));
    if(points.some(p=>p.response_basis==='segment_start'&&p.end_ms>start&&p.start_ms<end))
      card.append(node('p','caption trend-reference-note','空气参考不可用的片段，以本段首个有效点为零，观察气阻相对自身的变化；响应上升表示气阻下降。此零点不是空气校准，不同片段不直接比较。'));
    const controls=node('div','trend-controls'),scaleLabel=node('label','','趋势尺度 '),scale=node('select');
    scale.setAttribute('aria-label',`${label} 趋势尺度`);
    for(const minutes of TREND_WINDOWS){const o=node('option','',`${minutes} 分钟`);o.value=minutes;scale.append(o);}scale.value=settings.minutes;scaleLabel.append(scale);
    const toggleLabel=node('label','check'),toggle=node('input');toggle.type='checkbox';toggle.checked=settings.adjust;
    toggle.setAttribute('aria-label',`${label} 降低温湿度相关波动`);toggleLabel.append(toggle,document.createTextNode('降低温湿度相关波动'));
    controls.append(scaleLabel,toggleLabel);card.append(controls);
    const note=node('p','caption trend-fit-status'),legend=node('p','caption trend-legend'),chart=node('div','chart trend-chart'),readout=node('p','caption trend-readout','移动光标，与原始气体和温湿度曲线联动查看。'),phases=node('div','trend-phases');
    card.append(note,legend,chart,readout,node('p','caption trend-stage-note'),phases);
    const details=node('details','trend-details');details.append(node('summary','','拟合依据与限制'));
    details.append(node('p','caption','每段独立做稳健局部线性平滑，缺口、瓶次、传感器配置和状态变化处分开。温湿度调整至少需要连续 90 分钟及 25 点，分四段留出验证，最新一段也必须有效；检查不通过时仅平滑原始响应。'));
    details.append(node('p','caption','单瓶五分钟采样选 10 分钟时，以相邻两个真实采样桶做尾随平均，首个不足 10 分钟的点不拟合；15 分钟窗口的两端用相邻两桶暂估。10／15 分钟只改变曲线尺度，阶段方向至少按完整 30 分钟及六个有效点判断。'));
    details.append(node('p','caption','仅减少与传感器自身温度、湿度同步的短时分量；持续回温和气味变化仍可能混在慢趋势中，不能当作已恢复纯香气。首尾半个窗口为暂估，新采样会修订历史拟合。筛选范围只裁切显示，不重新决定模型。'));
    const fitInfo=node('div');details.append(fitInfo);card.append(details);
    const download=node('button','outline-button','导出这张趋势图 JSON');download.type='button';card.append(download);parent.append(card);
    let result,cursor,lastTime=null,lastWidth=0;
    const phaseNames={rising:'响应上升',steady:'响应缓变',falling:'响应回落',insufficient:'阶段数据不足'};
    function update(t) {
      lastTime=t;cursor?.(t);
      if(t<start||t>end){readout.textContent='所选时间不在本时段内。';return;}
      const r=result?.runs.find(r=>t>=r.start_ms&&t<r.end_ms),p=r?.points.find(p=>p.start_ms<=t&&p.end_ms>t);
      const value=v=>finite(v)?decimal(v,3):'—';
      readout.textContent=`${clock(t,true,true)} · 原始 ${value(p?.response)} · 慢趋势 ${value(p?.trend)}${p?.provisional&&finite(p?.trend)?'（暂估）':''} · ${r?.fit.status==='ready'?'已降低温湿度相关波动':finite(p?.trend)?'原始响应平滑':p?'片段较短，未拟合':'此时没有满足拟合条件的响应，不跨缺口推算'}`;
    }
    linked.push(update);
    function draw() {
      chart.replaceChildren();phases.replaceChildren();fitInfo.replaceChildren();cursor=null;
      const visible=result.runs.filter(r=>r.end_ms>start&&r.start_ms<end),adjusted=visible.filter(r=>r.fit.status==='ready').length;
      note.textContent=adjusted?`温湿度调整通过 ${adjusted} 个片段；其余片段保留原始响应平滑。`:
        settings.adjust?'当前可见片段仅平滑原始响应；温湿度调整的证据尚不足。':'当前只平滑原始响应。';
      if(!visible.some(r=>r.points.some(p=>finite(p.trend))))note.textContent=`连续片段尚不足 ${settings.minutes} 分钟或有效点不足，保留已有原始点，暂不拟合。`;
      legend.textContent=`粗实线：${settings.minutes} 分钟慢趋势 · 浅细线：原始响应${adjusted?' · 浅虚线：仅平滑的对照':''} · 粗虚线：首尾暂估`;
      card.querySelector('.trend-stage-note').textContent=`按完整 ${result.phase_window_minutes} 分钟阶段回看，范围边缘可能只显示其中一部分；短片段不强行判断方向。`;
      for(const run of visible) {
        fitInfo.append(node('p','caption',`${clock(run.start_ms,true)} — ${clock(run.end_ms,true)}：${run.fit.reason}${run.fit.status==='ready'?`；留出变化误差中位改善 ${decimal(run.fit.validation_gain*100,0)}%（不是去除噪声或香气影响的比例）`:''}。`));
        for(const p of run.phases.filter(p=>p.end_ms>start&&p.start_ms<end)) {
          const chip=node('div',`trend-phase trend-${p.state}`);
          chip.append(node('strong','',`${phaseNames[p.state]}${p.provisional&&p.state!=='insufficient'?' · 暂估':''}`),node('span','',`${clock(Math.max(start,p.start_ms),true)} — ${clock(Math.min(end,p.end_ms),true)}`));phases.append(chip);
        }
      }
      const vals=visible.flatMap(r=>r.points.filter(p=>p.time_ms>=start&&p.time_ms<=end).flatMap(p=>[p.response,p.trend,p.raw_trend])).filter(finite);
      if(!vals.length){chart.append(node('p','empty','本时段没有可比较的气体响应，先保留原始测量。'));return;}
      const W=Math.max(320,chart.clientWidth||600),H=235,L=51,R=14,T=25,Y=196;
      lastWidth=chart.clientWidth;
      const min=Math.min(...vals),max=Math.max(...vals),pad=Math.max(.003,(max-min)*.12),low=min-pad,high=max+pad;
      const x=t=>L+(t-start)/Math.max(1,end-start)*(W-L-R),y=v=>Y-(v-low)/(high-low)*(Y-T);
      const svg=svgNode('svg',{viewBox:`0 0 ${W} ${H}`,role:'img','aria-label':`${label} 气味慢趋势`});chart.append(svg);
      for(let i=0;i<=3;i++){const v=low+(high-low)*i/3;svg.append(svgNode('line',{x1:L,x2:W-R,y1:y(v),y2:y(v),class:'grid'}),svgNode('text',{x:L-7,y:y(v)+4,'text-anchor':'end'},decimal(v,3)));}
      const ticks=W<500?2:4;
      for(let i=0;i<=ticks;i++){const t=start+(end-start)*i/ticks;svg.append(svgNode('text',{x:x(t),y:H-10,'text-anchor':i===0?'start':i===ticks?'end':'middle'},clock(t,true)));}
      function line(points,field,cls) {
        let part=[];
        function flush(){if(!part.length)return;const d=part.map((p,i)=>`${i?'L':'M'}${x(p.time_ms).toFixed(2)},${y(p[field]).toFixed(2)}`).join(' ');svg.append(svgNode('path',{d,class:`data-line ${cls}`}));if(part.length===1)svg.append(svgNode('circle',{cx:x(part[0].time_ms),cy:y(part[0][field]),r:2,class:cls}));part=[];}
        for(const p of points){if(finite(p[field]))part.push(p);else flush();}flush();
      }
      for(const run of visible) {
        const pts=run.points.filter(p=>p.time_ms>=start&&p.time_ms<=end);
        line(pts,'response','trend-original');if(run.fit.status==='ready')line(pts,'raw_trend','trend-unadjusted');
        // Shared boundary point joins solid and tentative styles without a jump.
        let part=[],prior=null;
        for(const p of pts){if(prior&&p.provisional!==prior.provisional){line(part,'trend',prior.provisional?'trend-estimate':'trend-main');part=[prior];}part.push(p);prior=p;}
        if(prior)line(part,'trend',prior.provisional?'trend-estimate':'trend-main');
      }
      cursor=timeCursor(svg,{x,top:T,bottom:Y,start,end});
      const follow=e=>{const box=svg.getBoundingClientRect(),t=Math.max(start,Math.min(end,start+((e.clientX-box.left)/box.width*W-L)/(W-L-R)*(end-start)));onTime(t);};
      svg.addEventListener('pointermove',follow);svg.addEventListener('click',follow);
      if(lastTime!==null)update(lastTime);
    }
    function calculate(){result=analyze(points,settings);draw();}
    scale.addEventListener('change',()=>{settings.minutes=Number(scale.value);calculate();});toggle.addEventListener('change',()=>{settings.adjust=toggle.checked;calculate();});
    download.addEventListener('click',()=>{
      const runs=result.runs.filter(r=>r.end_ms>start&&r.start_ms<end).map(r=>({...r,points:r.points.filter(p=>p.end_ms>start&&p.start_ms<end),phases:r.phases.filter(p=>p.end_ms>start&&p.start_ms<end)}));
      const data={...result,runs,scope,display_start_ms:start,display_end_ms:end,generated_at_ms:ctx.data.generated_at_ms};
      const url=URL.createObjectURL(new Blob([JSON.stringify(data,null,2)],{type:'application/json'})),a=node('a');a.href=url;a.download='vinlumis-slow-response.json';a.click();setTimeout(()=>URL.revokeObjectURL(url),1000);
    });
    calculate();
    const observer=new ResizeObserver(()=>{if(!card.isConnected)observer.disconnect();else if(chart.clientWidth>0&&chart.clientWidth!==lastWidth)draw();});observer.observe(chart);
  };
  window.SlowTrend=api;
})();
