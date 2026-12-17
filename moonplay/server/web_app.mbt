///|
fn web_app() -> String {
  let content =
    #|'use strict';
    #|const $ = id => document.getElementById(id);
    #|const el = (tag,cls='',text='') => {
    #|  const node = document.createElement(tag);
    #|  node.className = cls;
    #|  node.textContent = text;
    #|  return node;
    #|};
    #|const paths = {
    #|  key:'M14 12a5 5 0 1 0-2-2L3 19v2h4l1-3h3v-3Z',
    #|  plus:'M12 5v14M5 12h14',close:'M6 6l12 12M18 6 6 18',
    #|  play:'M7 4 20 12 7 20Z',pause:'M6 4h4v16H6ZM14 4h4v16h-4Z',
    #|  stop:'M5 5h14v14H5Z',prev:'M18 5 8 12l10 7ZM5 5v14',next:'M6 5l10 7-10 7ZM19 5v14',
    #|  shuffle:'M3 6h3c5 0 7 12 12 12h3l-3-3m0 6 3-3M3 18h3q2 0 4-3m4-6q2-3 4-3h3l-3-3m0 6 3-3',
    #|  repeat:'M3 11V8q0-3 3-3h14l-3-3m0 6 3-3M21 13v3q0 3-3 3H4l3 3m0-6-3 3',
    #|  link:'M10 14l4-4M9 8l3-3a5 5 0 0 1 7 7l-3 3M8 9l-3 3a5 5 0 0 0 7 7l3-3',
    #|  search:'M16 16l5 5M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 0 1 15 0',
    #|  refresh:'M21 10a9 9 0 0 0-16-4L3 9m0-5v5h5M3 14a9 9 0 0 0 16 4l2-3m0 5v-5h-5',
    #|  edit:'M14 5l5 5M4 20l5-1L21 7l-4-4L5 15Z',
    #|  speaker:'M5 3h14v18H5ZM12 6v1M16 14a4 4 0 1 1-8 0 4 4 0 0 1 8 0',
    #|  volume:'M3 9h4l5-4v14l-5-4H3ZM16 8a6 6 0 0 1 0 8M19 5a10 10 0 0 1 0 14',
    #|  muted:'M3 9h4l5-4v14l-5-4H3ZM16 9l6 6m0-6-6 6',
    #|  pair:'M2 5h8v14H2ZM14 5h8v14h-8ZM6 14v1m12-1v1',
    #|  mic:'M9 5a3 3 0 1 1 6 0v6a3 3 0 1 1-6 0ZM5 10v1a7 7 0 0 0 14 0v-1M12 18v4',
    #|  wave:'M3 10v4m4-8v12m5-15v18m5-14v10m4-7v4',
    #|  sliders:'M3 6h5m4 0h9M8 4h4v4H8ZM3 17h11m4 0h3m-7-2h4v4h-4Z',
    #|  note:'M9 17V6l11-3v12M9 17a3 3 0 1 1-6 0 3 3 0 1 1 6 0M20 15a3 3 0 1 1-6 0 3 3 0 1 1 6 0',
    #|  insert:'M3 5h18M3 11h8m-8 6h7m5-6 6 4-6 4Z',
    #|  up:'M5 12l7-7 7 7M12 5v15',down:'M5 12l7 7 7-7M12 19V4'
    #|};
    #|function icon(name) {
    #|  const svg=document.createElementNS('http://www.w3.org/2000/svg','svg');
    #|  svg.setAttribute('viewBox','0 0 24 24');
    #|  svg.setAttribute('fill',['play','pause','prev','next','stop'].includes(name)?'currentColor':'none');
    #|  svg.setAttribute('stroke','currentColor');
    #|  svg.setAttribute('stroke-width','1.8');
    #|  svg.setAttribute('stroke-linecap','round');
    #|  svg.setAttribute('stroke-linejoin','round');
    #|  svg.setAttribute('aria-hidden','true');
    #|  const path=document.createElementNS(svg.namespaceURI,'path');
    #|  path.setAttribute('d',paths[name]);
    #|  svg.append(path);
    #|  return svg;
    #|}
    #|document.querySelectorAll('[data-icon]').forEach(n=>n.prepend(icon(n.dataset.icon)));
    #|const enc=encodeURIComponent;
    #|let token='',data=null,id='',songs=[],total=0,offset=0,pane='library',pending=0;
    #|let searchSerial=0,done=0,pollID=0,coverKey='',artUrl='',coverAbort,thumbAbort,dialogAbort;
    #|let roomKey='',queueKey='',speakerKey='',toastTimer,submitAction,refreshing=false;
    #|const current=()=>data?.groups[id];
    #|const group=()=>'/groups/'+enc(id);
    #|const control=(command,options={})=>write(group()+'/control','POST',{command,...options});
    #|const queue=(command,options={})=>write(group()+'/queue','POST',{command,...options});
    #|const msg={
    #|  invalid_command:'参数无效或当前音源不可用，请检查房间和音源设置',
    #|  invalid_calibration:'校准已失效，请检查音箱连接并重新测量',
    #|  calibration_in_progress:'房间正在校准，请稍后再试',
    #|  revision_conflict:'房间已变化，请确认最新状态后重试',
    #|  already_exists:'房间编号已存在',speaker_offline:'音箱已离线',
    #|  unsupported_command:'此音箱不支持该操作',library_busy:'曲库正在处理其他任务',
    #|  library_unavailable:'无法读取曲库，请检查宿主的目录权限',
    #|  state_save_failed:'保存失败，请检查宿主存储空间'
    #|};
    #|function notify(text) {
    #|  clearTimeout(toastTimer);
    #|  $('toast').textContent=text;
    #|  toastTimer=setTimeout(()=>$('toast').textContent='',3800);
    #|}
    #|function handle(error) {
    #|  if (error.name==='AbortError') return;
    #|  if (error.status===401) {
    #|    if (!$('sheet').open || $('heading').textContent!=='连接设置') account();
    #|    $('error').textContent=token?'控制令牌无效，请重新输入':'请输入宿主设置的控制令牌';
    #|    return;
    #|  }
    #|  const text=error instanceof TypeError?'连接失败，请检查发送端是否在线':error.message;
    #|  if ($('sheet').open) $('error').textContent=text;
    #|  else notify(text);
    #|}
    #|const guard=fn=>(...args)=>Promise.resolve().then(()=>fn(...args)).catch(handle);
    #|const bind=(key,fn)=>$(key).onclick=guard(fn);
    #|async function api(path,method='GET',value,opts={}) {
    #|  const headers={};
    #|  if(token)headers.Authorization='Bearer '+token;
    #|  if(value!==undefined) headers['Content-Type']='application/json';
    #|  const response=await fetch('/api/v1'+path,{
    #|    method,headers,cache:'no-store',redirect:'error',signal:opts.signal,body:JSON.stringify(value)
    #|  });
    #|  if(!response.ok) {
    #|    const detail=await response.json().catch(()=>({}));
    #|    const error=new Error(msg[detail.code]||('请求失败（'+response.status+'）'));
    #|    error.status=response.status;
    #|    throw error;
    #|  }
    #|  if(opts.blob)return response.blob();
    #|  return response.status===204 ? {} : response.json();
    #|}
    #|async function write(path,method='POST',value) {
    #|  pending++;
    #|  try {
    #|    const result=await api(path,method,value);
    #|    if(result.snapshot) render(result.snapshot);
    #|    else await sync();
    #|    return result;
    #|  } finally {pending--}
    #|}
    #|const time=ms=>{
    #|  const s=Math.max(0,Math.floor((ms||0)/1000));
    #|  return Math.floor(s/60)+':'+String(s%60).padStart(2,'0');
    #|};
    #|function button(text,handler,cls='flat',glyph) {
    #|  const b=el('button',cls,cls==='icon'?'':text);
    #|  b.type='button';
    #|  b.title=text;
    #|  b.setAttribute('aria-label',text);
    #|  if(glyph)b.prepend(icon(glyph));
    #|  b.onclick=guard(handler);
    #|  return b;
    #|}
    #|function labelIcon(k,glyph,title) {
    #|  const b=$(k);
    #|  if(b.dataset.icon!==glyph){b.replaceChildren(icon(glyph));b.dataset.icon=glyph}
    #|  b.title=title;
    #|  b.setAttribute('aria-label',title);
    #|}
    #|function empty(root,glyph,title,description) {
    #|  const n=el('li','empty');
    #|  n.append(icon(glyph),el('strong','',title),el('span','',description));
    #|  root.append(n);
    #|}
    #|async function sync() {
    #|  const query=++pollID,latest=await api('/snapshot');
    #|  if(query<done)return;
    #|  done=query;
    #|  render(latest);
    #|  $('status').textContent='已连接';
    #|  $('status').classList.add('ok');
    #|}
    #|function render(snapshot) {
    #|  if(data && snapshot.revision<data.revision && pending)return;
    #|  data=snapshot;
    #|  if(!Object.hasOwn(data.groups,id))id=data.default_group_id;
    #|  const r=current(),p=r.playlist,md=r.current_metadata||{};
    #|  const rooms=Object.values(data.groups);
    #|  const roomSig=JSON.stringify(rooms.map(g=>[g.id,g.name]));
    #|  if(roomSig!==roomKey) {
    #|    roomKey=roomSig;
    #|    $('rooms').replaceChildren(...rooms.map(g=>{
    #|      const b=button(g.name,()=>{id=g.id;render(data);b.scrollIntoView({block:'nearest',inline:'nearest'})},'room');
    #|      b.dataset.id=g.id;
    #|      return b;
    #|    }));
    #|  }
    #|  for(const b of $('rooms').children)b.setAttribute('aria-pressed',String(b.dataset.id===id));
    #|  const playing=r.playback_state==='playing';
    #|  const devices=r.members.map(k=>data.speakers[k]).filter(Boolean);
    #|  const online=devices.filter(s=>s.online && s.roles?.includes('player@v1'));
    #|  const input=r.source?.kind||'';
    #|  const fallback={'test-tone':'测试音 · 440 Hz',pcm:r.live?'实时音频':'应用音频',http:'网络音频',file:'本地音频',library:'曲库音频'};
    #|  $('room-name').textContent=r.name;
    #|  $('revision').textContent='REV '+data.revision;
    #|  $('song').textContent=md.title||fallback[input]||'选择一首歌';
    #|  $('song').title=$('song').textContent;
    #|  $('artist').textContent=[md.artist,md.album].filter(Boolean).join(' · ') ||
    #|    (r.source_error?'音源读取失败':!fallback[input]?'从曲库或网络地址开始播放':!online.length?'等待音箱连接':r.name);
    #|  $('playing').textContent=r.source_error?'读取失败':r.calibrating?'正在校准':playing?(online.length?'正在播放':'等待音箱'):r.playback_state==='paused'?'已暂停':'已停止';
    #|  $('codec').textContent=online[0]?.codec?.toUpperCase()||'';
    #|  labelIcon('play',playing?'pause':'play',playing?'暂停':'播放');
    #|  labelIcon('mute',r.muted?'muted':'volume',r.muted?'取消静音':'静音');
    #|  $('play').disabled=!fallback[input]||!!r.source_error;
    #|  for(const k of ['prev','next','repeat','shuffle','save','empty']) $(k).disabled=!p;
    #|  $('shuffle').setAttribute('aria-pressed',String(!!p?.shuffle));
    #|  $('repeat').setAttribute('aria-pressed',String(!!p && p.repeat!=='off'));
    #|  $('repeat').title=({off:'顺序播放',one:'单曲循环',all:'列表循环'})[p?.repeat||'off'];
    #|  $('repeat').setAttribute('aria-label',$('repeat').title+'，切换模式');
    #|  $('repeat').classList.toggle('one',p?.repeat==='one');
    #|  $('queue-count').textContent=p?.tracks.length||0;
    #|  $('seek').disabled=!r.seekable;
    #|  if(!editing('seek')) {
    #|    $('seek').max=r.duration_ms||1;
    #|    $('seek').value=r.position_ms||0;
    #|    $('pos').textContent=time(r.position_ms);
    #|    $('seek').setAttribute('aria-valuetext',time(r.position_ms));
    #|  }
    #|  $('duration').textContent=time(r.duration_ms);
    #|  if(!editing('volume')) {
    #|    $('volume').value=r.volume;
    #|    $('level').value=r.volume;
    #|  }
    #|  const sig=JSON.stringify([id,r.members,devices,r.stereo_pair]);
    #|  $('count').textContent=online.length+' / '+devices.length+' 在线';
    #|  if(sig!==speakerKey){
    #|    speakerKey=sig;
    #|    drawDevices(devices);
    #|  }
    #|  $('cal').disabled=online.length<2||online.length>16;
    #|  $('pair').disabled=devices.length<2;
    #|  $('pair').lastChild.textContent=r.stereo_pair?'管理配对':'立体声配对';
    #|  const key=JSON.stringify([id,md.track_id,md.title,r.artwork_id,r.artwork_url,md.artwork_url,p?.current_index]);
    #|  if(coverKey!==key){
    #|    coverKey=key;
    #|    showCover(r.artwork_url||md.artwork_url);
    #|    for(const row of $('tracks').children)row.classList.toggle('selected',row.dataset.id===md.track_id);
    #|  }
    #|  const q=JSON.stringify([id,p]);
    #|  if(q!==queueKey){queueKey=q;drawQueue(p)}
    #|}
    #|function editing(key) {return $(key).matches(':active') || $(key).dataset.busy==='yes'}
    #|function slider(key,result,post,format=String) {
    #|  const input=$(key);
    #|  input.oninput=()=>{$(result).textContent=format(Number(input.value)); input.setAttribute('aria-valuetext',format(Number(input.value)))};
    #|  input.onchange=guard(async()=>{
    #|    input.dataset.busy='yes';
    #|    try {await post(Number(input.value))}
    #|    finally {delete input.dataset.busy}
    #|  });
    #|}
    #|async function showCover(url) {
    #|  coverAbort?.abort();
    #|  if(artUrl)URL.revokeObjectURL(artUrl);
    #|  $('cover').hidden=true;
    #|  if(!url)return;
    #|  coverAbort=new AbortController();
    #|  const signal=coverAbort.signal;
    #|  try {
    #|    const blob=await api(group()+'/artwork','GET',undefined,{signal,blob:true});
    #|    if(signal.aborted)return;
    #|    artUrl=URL.createObjectURL(blob);
    #|    $('cover').src=artUrl;
    #|    $('cover').onload=()=>$('cover').hidden=false;
    #|    $('cover').onerror=()=>$('cover').hidden=true;
    #|  } catch(e){if(e.status===401)handle(e)}
    #|}
    #|function info(title,sub,fn,cls='info') {
    #|  const n=fn?button(title,fn,cls):el('div',cls);
    #|  n.replaceChildren(el('strong','',title),el('small','',sub||''));
    #|  return n;
    #|}
    #|function drawDevices(speakers) {
    #|  const target=$('devices');
    #|  target.replaceChildren();
    #|  for(const s of speakers) {
    #|    const row=el('li','item flex');
    #|    const tile=el('span','tile');
    #|    tile.append(icon('speaker'));
    #|    const role={left:'左声道',right:'右声道',mono:'单声道',stereo:'立体声'}[s.channel_role];
    #|    const label=s.online?(s.available?role||'在线':'外部音源'):'离线';
    #|    row.append(tile,info(s.name||s.id,label+(s.online?' · '+(s.muted?'静音':'音量 '+s.volume):''),()=>deviceSettings(s)),
    #|      button('音箱设置',()=>deviceSettings(s),'icon','sliders'));
    #|    target.append(row);
    #|  }
    #|  if(!speakers.length)empty(target,'speaker','暂无音箱','连接音箱后可在这里分配房间和调节音量。');
    #|}
    #|function drawQueue(p) {
    #|  const list=$('queue-list');
    #|  list.replaceChildren();
    #|  if(!p){empty(list,'note','队列为空','在曲库中点按加号，将歌曲加入队列。');return}
    #|  p.tracks.forEach((t,index)=>{
    #|    const row=el('li','flex item');
    #|    row.setAttribute('aria-current',String(index===p.current_index));
    #|    const name=t.title||t.uri;
    #|    const up=button('上移',()=>queue('move',{from_index:index,to_index:index-1}),'icon','up');
    #|    const down=button('下移',()=>queue('move',{from_index:index,to_index:index+1}),'icon','down');
    #|    up.disabled=index===0;down.disabled=index===p.tracks.length-1;
    #|    row.append(el('span','tile',String(index+1).padStart(2,'0')),
    #|      info(name,index===p.current_index?'当前曲目':'播放此曲',()=>queue('play_index',{index})),
    #|      up,down,button('从队列移除',()=>queue('remove',{index}),'icon','close'));
    #|    list.append(row);
    #|  });
    #|}
    #|async function showLists() {
    #|  const result=await api('/playlists');
    #|  const list=$('playlists');
    #|  list.replaceChildren();
    #|  for(const [name,p] of Object.entries(result.playlists)) {
    #|    const item=el('li','flex item');
    #|    item.append(info(name,p.tracks.length+' 首',()=>write(group(),'PATCH',{playlist:name})),
    #|      button('播放',()=>write(group(),'PATCH',{playlist:name}),'icon','play'),
    #|      button('删除歌单',()=>openSheet('删除歌单','删除',()=>{
    #|        note('删除「'+name+'」后，当前房间的队列会保留。');
    #|      },async()=>{await write('/playlists/'+enc(name),'DELETE');await showLists()}),'icon','close'));
    #|    list.append(item);
    #|  }
    #|  if(!list.children.length)empty(list,'note','暂无歌单','把播放队列存为歌单，其他房间也能使用。');
    #|}
    #|function switchTo(name) {
    #|  pane=name;
    #|  for(const b of $('tabs').querySelectorAll('[data-pane]')){
    #|    b.setAttribute('aria-pressed',String(b.dataset.pane===pane));
    #|    $(b.dataset.pane).hidden=b.dataset.pane!==pane;
    #|  }
    #|  if(name==='lists')return showLists();
    #|}
    #|function source(t) {return {kind:'library',uri:t.id,metadata:{title:t.title}}}
    #|async function loadLibrary() {
    #|  const serial=++searchSerial;
    #|  const search=new URLSearchParams({query:$('query').value,limit:30,offset});
    #|  const result=await api('/library/tracks?'+search);
    #|  if(serial!==searchSerial)return;
    #|  if(offset && !result.tracks.length) {offset=0;return loadLibrary()}
    #|  total=result.total;songs=result.tracks;
    #|  const root=$('tracks');
    #|  thumbAbort?.abort();thumbAbort=new AbortController();
    #|  root.replaceChildren();
    #|  $('back').disabled=offset===0;$('forward').disabled=offset+songs.length>=total;
    #|  $('amount').textContent=total?(offset+1)+'–'+(offset+songs.length)+' / '+total+' 首':'0 首';
    #|  $('all').disabled=songs.length===0;
    #|  for(const track of songs) {
    #|    const row=el('li','row'),tile=el('span','tile');
    #|    row.dataset.id=track.id;
    #|    row.classList.toggle('selected',current()?.current_metadata?.track_id===track.id);
    #|    tile.append(icon('note'));
    #|    if(track.artwork_url) {
    #|      const signal=thumbAbort.signal;
    #|      const img=el('img');
    #|      img.alt='';img.hidden=true;
    #|      img.onload=()=>img.hidden=false;
    #|      tile.append(img);
    #|      const fetchThumbnail=async()=>{
    #|        try{
    #|          const blob=await api('/library/tracks/'+enc(track.id)+'/artwork','GET',undefined,{signal,blob:true});
    #|          if(signal.aborted)return;
    #|          const url=URL.createObjectURL(blob);
    #|          signal.addEventListener('abort',()=>URL.revokeObjectURL(url),{once:true});
    #|          img.src=url;
    #|        }catch(e){if(e.status===401)handle(e)}
    #|      };
    #|      if('IntersectionObserver' in window){
    #|        const observer=new IntersectionObserver(entries=>{
    #|          if(entries.some(i=>i.isIntersecting)){observer.disconnect();fetchThumbnail()}
    #|        });
    #|        signal.addEventListener('abort',()=>observer.disconnect(),{once:true});
    #|        observer.observe(img.parentElement);
    #|      }else{fetchThumbnail()}
    #|    }
    #|    const play=button('播放 '+track.title,()=>write(group(),'PATCH',{playlist:{tracks:[source(track)]}}),'cell');
    #|    play.replaceChildren(tile,info(track.title,track.artist||'未知艺术家',null,'truncate'));
    #|    const commands=el('div','actions flex');
    #|    commands.append(button('下一首播放',async()=>{await queue('play_next',{tracks:[source(track)]});notify('已插入队列')},'icon','insert'),
    #|      button('加入队列',async()=>{await queue('append',{tracks:[source(track)]});notify('已加入播放队列')},'icon','plus'));
    #|    row.append(play,el('span','album truncate',track.album||'—'),el('span','time',time(track.duration_ms)),commands);
    #|    root.append(row);
    #|  }
    #|  if(!songs.length)empty(root,'note',$('query').value?'没有匹配的曲目':'曲库为空',$('query').value?'换个关键词再试。':'在宿主中选择音乐目录后刷新，或添加网络音源。');
    #|}
    #|async function meterStatus() {
    #|  const scan=await api('/library/loudness/status');
    #|  $('analysis').textContent=(scan.running?'正在分析响度':'已分析响度')+' · '+scan.scanned+' / '+scan.total+' 首'+(scan.failed?'，'+scan.failed+' 项失败':'');
    #|  $('measure').disabled=scan.running||scan.refreshing||scan.pending===0;
    #|}
    #|function openSheet(title,submit,draw,save) {
    #|  dialogAbort?.abort();
    #|  dialogAbort=new AbortController();
    #|  $('heading').textContent=title;$('error').textContent='';
    #|  $('fields').replaceChildren();
    #|  $('submit').textContent=submit||'完成';
    #|  $('submit').disabled=false;
    #|  $('submit').hidden=!submit;
    #|  submitAction=save;
    #|  draw();
    #|  if(!$('sheet').open)$('sheet').showModal();
    #|  const input=$('fields').querySelector('input:not([type=checkbox]),select,textarea');
    #|  (input||$('close')).focus();
    #|}
    #|$('sheet').onclose=()=>dialogAbort?.abort();
    #|bind('close',()=>$('sheet').close());
    #|$('settings').onsubmit=guardSubmit;
    #|function guardSubmit(event) {
    #|  event.preventDefault();
    #|  if($('submit').disabled)return;
    #|  const signal=dialogAbort.signal;
    #|  $('error').textContent='';
    #|  $('submit').disabled=true;
    #|  guard(async()=>{
    #|    try {
    #|      const keep=await submitAction?.(signal);
    #|      if(!keep && !signal.aborted)$('sheet').close();
    #|    } finally {if(!signal.aborted)$('submit').disabled=false}
    #|  })();
    #|}
    #|function note(text) {const p=el('p','',text);$('fields').append(p);return p}
    #|function extra(text,fn,cls='outline') {
    #|  const b=button(text,fn,cls);$('fields').append(b);return b;
    #|}
    #|function field(name,type='text',value='',attrs={}) {
    #|  const label=el('label',type==='checkbox'?'check':'',name);
    #|  const input=el(['select','textarea'].includes(type)?type:'input');
    #|  if(input.tagName==='INPUT')input.type=type;
    #|  if(type==='select'){
    #|    for(const [key,text] of attrs.options)input.append(new Option(text,key));
    #|    delete attrs.options;
    #|  }
    #|  if(type==='checkbox')input.checked=!!value;
    #|  else input.value=value;
    #|  Object.assign(input,attrs);
    #|  if(type==='checkbox')label.prepend(input);
    #|  else label.append(input);
    #|  $('fields').append(label);
    #|  return input;
    #|}
    #|function range(label,value,min,max,step=1,unit='') {
    #|  const control=field(label,'range','',{min,max,step});
    #|  const caption=control.parentElement.firstChild;
    #|  control.value=value;
    #|  control.oninput=()=>caption.textContent=label+'  '+control.value+unit;
    #|  control.oninput();
    #|  return control;
    #|}
    #|function account() {
    #|  let secret;
    #|  openSheet('连接设置','连接',()=>{
    #|    note('令牌只在当前页面使用，刷新页面后需重新输入。');
    #|    secret=field('控制令牌','password','',{autocomplete:'off',placeholder:'未启用令牌时留空'});
    #|  },async()=>{
    #|    token=secret.value.trim();
    #|    secret.value='';
    #|    data=null;coverKey='';
    #|    await load();
    #|  });
    #|}
    #|function newRoom() {
    #|  let name;
    #|  openSheet('新建房间','创建',()=>{
    #|    name=field('房间名称','text','',{required:true,maxLength:32,placeholder:'例如 书房'});
    #|  },async()=>{
    #|    const key=name.value.trim();
    #|    await write('/groups','POST',{id:key,name:key,playback_state:'stopped'});
    #|    id=key;render(data);
    #|  });
    #|}
    #|function editRoom() {
    #|  const r=current(),path=group();let name,keep;
    #|  openSheet('管理房间','保存',()=>{
    #|    name=field('房间名称','text',r.name,{required:true,maxLength:64});
    #|    keep=field('调音量时保留音箱之间的音量差','checkbox',r.preserve_volume_offsets);
    #|    if(id!==data.default_group_id){
    #|      if(r.members.length)note('移出全部设备后可以删除此房间。');
    #|      else extra('删除此房间',()=>openSheet('删除房间','确定删除',()=>note('「'+r.name+'」的队列和音效设置也将移除。'),()=>write(path,'DELETE').then(()=>{})),'outline danger');
    #|    }
    #|  },async()=>{await write(path,'PATCH',{name:name.value.trim(),preserve_volume_offsets:keep.checked})});
    #|}
    #|function chooseMembers() {
    #|  const r=current(),path=group();let manual;
    #|  const fields=[];
    #|  openSheet('管理音箱','应用',()=>{
    #|    note('选中的音箱将移入本房间。也可填写尚未上线的设备编号。');
    #|    for(const s of Object.values(data.speakers)){
    #|      fields.push([s.id,field((s.name||s.id)+' · '+(data.groups[s.group_id]?.name||'未分组'),'checkbox',r.members.includes(s.id))]);
    #|    }
    #|    manual=field('其他设备编号','text','',{placeholder:'使用英文逗号分隔'});
    #|    extra('管理设备授权',()=>deviceAccess());
    #|  },async()=>{
    #|    const ids=fields.filter(([,b])=>b.checked).map(([key])=>key);
    #|    const members=[...new Set(ids.concat(manual.value.split(',').map(k=>k.trim()).filter(Boolean)))];
    #|    await write(path+'/members','PUT',{members});
    #|  });
    #|}
    #|function pairing() {
    #|  const r=current(),path=group()+'/stereo-pair',pair=r.stereo_pair;
    #|  const options=r.members.map(k=>[k,data.speakers[k]?.name||k]);let left,right;
    #|  openSheet('立体声配对','保存',()=>{
    #|    left=field('左声道','select',pair?.left_speaker_id||options[0][0],{options});
    #|    right=field('右声道','select',pair?.right_speaker_id||options[1][0],{options});
    #|    if(pair){
    #|      if(pair.left_speaker_id&&pair.right_speaker_id)extra('交换左右声道',async()=>{await write(path+'/swap','POST',{});$('sheet').close()});
    #|      extra('解除配对',async()=>{await write(path,'DELETE');$('sheet').close()});
    #|    }
    #|  },async()=>{
    #|    if(left.value===right.value)throw new Error('左右声道需要选择不同的音箱');
    #|    await write(path,'PUT',{left_speaker_id:left.value,right_speaker_id:right.value});
    #|  });
    #|}
    #|async function deviceAccess(s) {
    #|  const security=await api('/security');
    #|  const path='/security/trusted-devices',all=security.trusted_devices;
    #|  const current=all.find(d=>d.client_id===s?.id);
    #|  let key,name,level;
    #|  openSheet('设备授权','保存授权',()=>{
    #|    note(security.require_trusted_device?'只允许已授权的音箱连接。':'未授权的音箱可播放，不能控制房间。');
    #|    key=field('设备编号','text',s?.id||'',{required:true,maxLength:128,readOnly:!!s});
    #|    name=field('显示名称','text',current?.name||s?.name||'',{maxLength:128});
    #|    level=field('操作权限','select',current?.trust_level||'player-only',{options:[
    #|      ['player-only','仅播放'],['readonly','只读'],['native','可用媒体键控制房间']
    #|    ]});
    #|    if(current)extra('撤销授权',async()=>{
    #|      await write(path+'/'+enc(s.id),'DELETE');$('sheet').close();notify('已撤销设备授权');
    #|    },'outline danger');
    #|    if(!s&&all.length){
    #|      note('已授权的设备');
    #|      for(const d of all)extra(d.name+' · '+d.client_id,()=>deviceAccess({id:d.client_id,name:d.name}));
    #|    }
    #|  },async()=>{
    #|    if(key.value!==key.value.trim())throw new Error('设备编号首尾不能有空格');
    #|    if(!s&&all.some(d=>d.client_id===key.value))throw new Error('请从已授权的设备中选择该音箱');
    #|    await write(path,'POST',{client_id:key.value,name:name.value.trim(),trust_level:level.value});
    #|    notify('已保存，音箱重连时更新权限');
    #|  });
    #|}
    #|function deviceSettings(s) {
    #|  const path='/speakers/'+enc(s.id);
    #|  let volume,mute,delay,role;
    #|  openSheet(s.name||s.id,'保存',()=>{
    #|    note('设备编号 · '+s.id);
    #|    if(s.online) {
    #|      volume=range('音量',s.volume,0,100);
    #|      mute=field('静音','checkbox',s.muted);
    #|      delay=field('声学延时（毫秒）','number',s.acoustic_delay_us/1000,{step:.001,min:0,max:5000,required:true});
    #|      extra('播放定位提示音',async()=>{await write(path+'/identify','POST',{});$('sheet').close()});
    #|    }
    #|    role=field('声道','select',s.channel_role||'stereo',{options:[['stereo','立体声'],['left','左声道'],['right','右声道'],['mono','单声道']]});
    #|    extra('房间均衡 · REW',()=>roomEq(path));
    #|    extra('设备授权与媒体键',()=>deviceAccess(s));
    #|  },async()=>{
    #|    if(s.online){
    #|      if(Number(volume.value)!==s.volume)await write(path+'/control','POST',{command:'volume',volume:Number(volume.value)});
    #|      if(mute.checked!==s.muted)await write(path+'/control','POST',{command:'mute',mute:mute.checked});
    #|      const us=Math.round(Number(delay.value)*1000);
    #|      if(us!==s.acoustic_delay_us)await write(path+'/control','POST',{command:'set_acoustic_delay',acoustic_delay_us:us});
    #|    }
    #|    if(role.value!==(s.channel_role||'stereo'))await write(path+'/channel-role','PUT',{channel_role:role.value});
    #|  });
    #|}
    #|async function roomEq(path) {
    #|  const url=path+'/room-eq';
    #|  const {room_eq:eq}=await api(url);
    #|  let enabled,preamp,bands,rew;
    #|  openSheet('音箱均衡','应用',()=>{
    #|    enabled=field('启用均衡','checkbox',eq.enabled);
    #|    preamp=range('前级增益',eq.preamp_db||0,-24,12,.5,' dB');
    #|    bands=field('参数均衡（JSON，最多 16 段）','textarea',JSON.stringify(eq.bands||[],null,2));
    #|    rew=field('或导入 REW 文本','textarea','',{placeholder:'Filter 1: ON PK Fc 120 Hz Gain -3 dB Q 1.2'});
    #|    extra('清除均衡',async()=>{await write(url,'DELETE');$('sheet').close()});
    #|  },async()=>{
    #|    let value;
    #|    if(rew.value.trim())value={rew_text:rew.value,enabled:true};
    #|    else value={enabled:enabled.checked,preamp_db:Number(preamp.value),bands:JSON.parse(bands.value)};
    #|    await write(url,'PUT',value);
    #|  });
    #|}
    #|function effects() {
    #|  const path=group(),fx=current().dsp||{};
    #|  let gain,bass,mid,high,normalize,limit,cross;
    #|  openSheet('房间音效','应用',()=>{
    #|    gain=range('增益',fx.gain_db||0,-24,12,.5,' dB');
    #|    bass=range('低频',fx.eq?.low_db||0,-12,12,.5,' dB');
    #|    mid=range('中频',fx.eq?.mid_db||0,-12,12,.5,' dB');
    #|    high=range('高频',fx.eq?.high_db||0,-12,12,.5,' dB');
    #|    cross=range('交叉淡化',fx.crossfade_ms||0,0,10000,100,' ms');
    #|    normalize=field('响度归一化','checkbox',fx.loudness_normalization);
    #|    limit=field('限幅保护','checkbox',fx.limiter_enabled??true);
    #|    extra('重置房间音效',async()=>{await write(path,'PATCH',{dsp:{}});$('sheet').close()});
    #|  },async()=>{
    #|    await write(path,'PATCH',{dsp:{...fx,gain_db:Number(gain.value),crossfade_ms:Number(cross.value),
    #|      eq:{low_db:Number(bass.value),mid_db:Number(mid.value),high_db:Number(high.value)},
    #|      loudness_normalization:normalize.checked,limiter_enabled:limit.checked}});
    #|  });
    #|}
    #|function network() {
    #|  let address;
    #|  openSheet('网络音源','播放',()=>{
    #|    note('请输入宿主已授权的 HTTP 或 HTTPS 音频文件地址。');
    #|    address=field('音频地址','url','',{placeholder:'https://…',required:true,maxLength:4096});
    #|  },async()=>{await write(group(),'PATCH',{source:{kind:'http',uri:address.value.trim()}})});
    #|}
    #|function saveList() {
    #|  const room=id;
    #|  let name;
    #|  openSheet('保存歌单','保存',()=>{
    #|    name=field('歌单名称','text','',{maxLength:40,required:true});
    #|    note('保存当前房间队列。同名歌单会被替换。');
    #|  },async()=>{
    #|    await write('/playlists/'+enc(name.value.trim()),'PUT',{source_group:room});
    #|    await switchTo('lists');
    #|  });
    #|}
    #|function makeWave(chunks,rate) {
    #|  const count=chunks.reduce((n,chunk)=>n+chunk.length,0);
    #|  if(count<rate)throw new Error('录音太短，请确认麦克风可用');
    #|  const bytes=new Uint8Array(44+count*2);
    #|  const view=new DataView(bytes.buffer);
    #|  function text(off,s){for(let i=0;i<s.length;i++)bytes[off+i]=s.charCodeAt(i)}
    #|  const u16=(off,v)=>view.setUint16(off,v,true), u32=(off,v)=>view.setUint32(off,v,true);
    #|  text(0,'RIFF');u32(4,36+count*2);text(8,'WAVEfmt ');u32(16,16);u16(20,1);u16(22,1);
    #|  u32(24,rate);u32(28,rate*2);u16(32,2);u16(34,16);text(36,'data');u32(40,count*2);
    #|  let index=44;
    #|  for(const chunk of chunks)for(const n of chunk){
    #|    view.setInt16(index,Math.round(Math.max(-1,Math.min(1,n))*32767),true);
    #|    index+=2;
    #|  }
    #|  const slices=[];
    #|  for(let i=0;i<bytes.length;i+=16384)slices.push(String.fromCharCode(...bytes.subarray(i,i+16384)));
    #|  return btoa(slices.join(''));
    #|}
    #|async function record(path,signal,progress) {
    #|  if(!window.isSecureContext||!navigator.mediaDevices?.getUserMedia||!window.AudioWorkletNode){
    #|    throw new Error('麦克风校准需要本机页面或 HTTPS，并需浏览器支持音频处理。也可上传 WAV 录音。');
    #|  }
    #|  const ctx=new AudioContext({sampleRate:48000});
    #|  const chunks=[];let stream,node,source,muted;
    #|  function release(){stream?.getTracks().forEach(t=>t.stop());source?.disconnect();node?.disconnect();muted?.disconnect()}
    #|  signal.addEventListener('abort',release,{once:true});
    #|  try {
    #|    await ctx.resume();
    #|    await ctx.audioWorklet.addModule('/ui/mic.js');
    #|    if(signal.aborted)return;
    #|    stream=await navigator.mediaDevices.getUserMedia({audio:{echoCancellation:false,noiseSuppression:false,autoGainControl:false}});
    #|    if(signal.aborted)return;
    #|    source=ctx.createMediaStreamSource(stream);
    #|    node=new AudioWorkletNode(ctx,'capture');
    #|    node.port.onmessage=event=>chunks.push(event.data);
    #|    muted=ctx.createGain();muted.gain.value=0;
    #|    source.connect(node).connect(muted).connect(ctx.destination);
    #|    const plan=await write(path+'/start','POST',{});
    #|    const end=performance.now()+plan.total_duration_ms+950;
    #|    while(!signal.aborted&&performance.now()<end){
    #|      progress.textContent='测量中，请保持安静。剩余 '+Math.ceil((end-performance.now())/1000)+' 秒';
    #|      await new Promise(resolve=>setTimeout(resolve,100));
    #|    }
    #|    if(signal.aborted)return;
    #|    release();
    #|    progress.textContent='分析录音中…';
    #|    return await write(path+'/analyze','POST',{session_id:plan.session_id,audio_base64:makeWave(chunks,ctx.sampleRate)});
    #|  } finally {release();await ctx.close()}
    #|}
    #|function calibrate() {
    #|  const path=group()+'/calibration';let progress;
    #|  function report(result) {
    #|    openSheet('校准结果',result.quality_passed?'应用延时':'',()=>{
    #|      note(result.quality_passed?'测量通过，请核对各音箱建议延时。':'测量质量不足，请保持环境安静后重试。');
    #|      result.speakers.forEach(s=>note(s.speaker_name+'  ·  '+(s.suggested_acoustic_delay_us/1000).toFixed(2)+' ms'));
    #|    },async()=>{await write(path+'/apply','POST',{session_id:result.session_id})});
    #|  }
    #|  openSheet('延时校准','使用麦克风测量',()=>{
    #|    note('房间将暂停音乐，依次发出短促测试音。请把麦克风放在聆听位置。录音仅发送到当前发送端进行分析。');
    #|    progress=note('准备好后开始测量，关闭窗口可停止录音。');
    #|    extra('改用外部录音',()=>{
    #|      let file,session;
    #|      openSheet('外部录音','分析 WAV',()=>{
    #|        note('先在外部设备上开始录音，点按下方按钮播放测试音。录完后上传 PCM WAV。');
    #|        extra('播放校准测试音',async ev=>{
    #|          session=await write(path+'/start','POST',{});
    #|          ev.target.disabled=true;
    #|          note('请持续录音至少 '+Math.ceil((session.total_duration_ms+900)/1000)+' 秒。');
    #|        });
    #|        file=field('录音文件','file','',{accept:'.wav,audio/wav',required:true});
    #|      },async()=>{
    #|        if(!session)throw new Error('请先播放校准测试音');
    #|        const raw=file.files[0];
    #|        if(raw.size>16777216)throw new Error('录音超过 16 MiB');
    #|        const value=await new Promise((ok,no)=>{
    #|          const reader=new FileReader();reader.onload=()=>ok(reader.result.split(',')[1]);reader.onerror=()=>no(reader.error);reader.readAsDataURL(raw);
    #|        });
    #|        report(await write(path+'/analyze','POST',{session_id:session.session_id,audio_base64:value}));
    #|        return true;
    #|      });
    #|    });
    #|  },async signal=>{
    #|    const result=await record(path,signal,progress);
    #|    if(result&&!signal.aborted)report(result);
    #|    return true;
    #|  });
    #|}
    #|async function load() {
    #|  await sync();
    #|  await Promise.all([loadLibrary(),meterStatus()]);
    #|}
    #|bind('new',newRoom);bind('account',account);bind('room-edit',editRoom);bind('assign',chooseMembers);
    #|bind('fx',effects);bind('pair',pairing);bind('cal',calibrate);bind('url',network);bind('save',saveList);
    #|bind('play',()=>control(current().playback_state==='playing'?'pause':'play'));
    #|bind('stop',()=>control('stop'));bind('prev',()=>control('previous'));bind('next',()=>control('next'));
    #|bind('shuffle',()=>control(current().playlist.shuffle?'unshuffle':'shuffle'));
    #|bind('repeat',()=>control('repeat_'+({off:'all',all:'one',one:'off'})[current().playlist.repeat]));
    #|bind('mute',()=>control(current().muted?'unmute':'mute'));
    #|slider('volume','level',volume=>control('volume',{volume}));
    #|slider('seek','pos',position_ms=>control('seek',{position_ms}),time);
    #|bind('empty',()=>openSheet('清空队列','清空',()=>note('当前房间将停止播放，已保存的歌单会保留。'),async()=>{await queue('clear')}));
    #|bind('all',()=>write(group(),'PATCH',{playlist:{tracks:songs.map(source)}}));
    #|bind('back',()=>{offset=Math.max(0,offset-30);return loadLibrary()});
    #|bind('forward',()=>{offset+=30;return loadLibrary()});
    #|bind('refresh',async()=>{
    #|  $('refresh').disabled=true;
    #|  try {
    #|    const result=await api('/library/refresh','POST',{});
    #|    offset=0;await loadLibrary();await meterStatus();
    #|    notify('曲库已刷新，共 '+result.total+' 首');
    #|  } finally {$('refresh').disabled=false}
    #|});
    #|bind('measure',async()=>{await api('/library/loudness/scan','POST',{});await meterStatus()});
    #|for(const b of $('tabs').querySelectorAll('[data-pane]'))b.onclick=guard(()=>switchTo(b.dataset.pane));
    #|let timer;
    #|$('query').addEventListener('input',()=>{
    #|  clearTimeout(timer);offset=0;timer=setTimeout(guard(loadLibrary),180);
    #|});
    #|let tick=0;
    #|async function poll() {
    #|  if(document.hidden||pending||refreshing||$('heading').textContent==='连接设置'&&$('sheet').open)return;
    #|  refreshing=true;
    #|  try {
    #|    if(!data)await load();
    #|    else {
    #|      await sync();
    #|      if(++tick%5===0)await meterStatus();
    #|    }
    #|  } catch(error){
    #|    $('status').textContent=error.status===401?'等待授权':'已断开';
    #|    $('status').classList.remove('ok');
    #|    if(error.status===401||!tick)handle(error);
    #|  } finally {refreshing=false}
    #|}
    #|poll();setInterval(poll,1000);
  content
}
