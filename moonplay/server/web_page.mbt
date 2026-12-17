///|
fn web_page() -> String {
  let content =
    #|<!doctype html>
    #|<html lang="zh-CN">
    #|<head>
    #|<meta charset="utf-8">
    #|<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
    #|<meta name="theme-color" content="#f5f5ef">
    #|<title>Moonplay · 音乐控制台</title>
    #|<link rel="stylesheet" href="/ui/app.css">
    #|<script src="/ui/app.js" defer></script>
    #|</head>
    #|<body>
    #|<a class="skip" href="#player">跳至播放控制</a>
    #|<header><div class="wrap flex">
    #|  <h1><svg viewBox="0 0 36 36" aria-hidden="true"><circle cx="18" cy="18" r="18" fill="#16463c"/><path d="M9 17v4m5-10v14m5-18v21m5-16v12m5-8v4" stroke="#dcfa92" stroke-width="2.7" stroke-linecap="round"/></svg>moonplay</h1>
    #|  <div class="spacer"></div><span class="signal" id="status" role="status">连接中</span>
    #|  <button id="account" class="icon" title="连接设置" aria-label="连接设置" data-icon="key"></button>
    #|</div></header>
    #|<main class="wrap">
    #|  <div class="bar"><nav id="rooms" aria-label="选择房间"></nav><button id="new" class="flat" data-icon="plus">新建房间</button></div>
    #|  <div class="layout">
    #|  <div class="left">
    #|    <section class="now" id="player" aria-label="播放控制" tabindex="-1">
    #|      <div class="cover">
    #|        <svg viewBox="0 0 300 300" role="img" aria-label="月亮与山峦的默认封面">
    #|          <defs>
    #|            <linearGradient id="sky" x2=".3" y2="1"><stop stop-color="#9fbfb0"/><stop offset="1" stop-color="#f2e4b4"/></linearGradient>
    #|            <pattern id="lines" width="5" height="5" patternUnits="userSpaceOnUse"><path stroke="#e4fac1" stroke-width="1.8" d="M0 1h5"/></pattern>
    #|          </defs>
    #|          <rect width="300" height="300" fill="url(#sky)"/><circle cx="197" cy="101" r="65" fill="#ff7144"/>
    #|          <path d="M0 130Q75 87 157 151T300 147V300H0Z" fill="#386d5d"/>
    #|          <path d="M0 203Q51 223 139 159T300 120V300H0Z" fill="#1b493c"/>
    #|          <path d="M0 266Q90 266 150 201T300 180V300H0Z" fill="url(#lines)"/>
    #|          <path d="M0 227Q97 146 205 232T300 241V300H0Z" fill="#11312b"/>
    #|          <circle cx="44" cy="43" r="15" stroke="#15382f" stroke-width="1.4" fill="none"/><circle cx="51" cy="43" r="15" stroke="#15382f" stroke-width="1.4" fill="none"/>
    #|        </svg>
    #|        <img id="cover" hidden alt="">
    #|      </div>
    #|      <div class="transport">
    #|        <div class="caption"><strong id="playing">等待播放</strong><span id="codec"></span><span class="spacer"></span><button id="fx" data-icon="sliders" class="flat">音效</button></div>
    #|        <div class="song"><h2 id="song">选择一首歌</h2><p id="artist">从曲库或网络地址开始播放</p></div>
    #|        <div class="progress"><span id="pos">0:00</span><input id="seek" type="range" min="0" max="1" value="0" aria-label="播放进度" disabled><span id="duration">0:00</span></div>
    #|        <div class="transport-buttons">
    #|          <button class="icon" id="shuffle" data-icon="shuffle" aria-label="随机播放" title="随机播放"></button>
    #|          <button class="icon" id="prev" data-icon="prev" aria-label="上一首" title="上一首"></button>
    #|          <button class="icon" id="play" data-icon="play" aria-label="播放"></button>
    #|          <button class="icon" id="next" data-icon="next" aria-label="下一首" title="下一首"></button>
    #|          <button class="icon" id="repeat" data-icon="repeat" aria-label="切换重复模式"></button>
    #|        </div>
    #|      </div>
    #|    </section>
    #|    <section class="music" aria-label="选曲和队列">
    #|      <div class="tabs flex" id="tabs">
    #|        <button data-pane="library" aria-pressed="true">曲库</button>
    #|        <button data-pane="queue" aria-pressed="false">播放队列 <span id="queue-count">0</span></button>
    #|        <button data-pane="lists" aria-pressed="false">歌单</button>
    #|        <span class="spacer"></span><button id="url" data-icon="link" class="flat">网络音源</button>
    #|      </div>
    #|      <div id="library">
    #|        <div class="tools flex">
    #|          <label class="search"><span data-icon="search"></span><input type="search" id="query" placeholder="搜索曲名、艺术家、专辑" aria-label="搜索曲库"></label>
    #|          <button id="refresh" class="icon outline" data-icon="refresh" aria-label="刷新曲库" title="刷新曲库"></button>
    #|          <button id="all" data-icon="play" class="primary">播放本页</button>
    #|        </div>
    #|        <div class="columns"><span>曲目</span><span>专辑</span><span>时长</span><span></span></div>
    #|        <ol id="tracks"></ol>
    #|        <div class="flex muted" id="pages"><span id="amount"></span><span class="spacer"></span>
    #|          <button class="flat" id="back">上一页</button><button class="flat" id="forward">下一页</button>
    #|        </div>
    #|      </div>
    #|      <div id="queue" hidden>
    #|        <div class="tools flex"><button class="outline" id="save" data-icon="plus">存为歌单</button><span class="spacer"></span><button id="empty" class="flat">清空队列</button></div>
    #|        <ol id="queue-list"></ol>
    #|      </div>
    #|      <div id="lists" hidden><ul id="playlists"></ul></div>
    #|    </section>
    #|  </div>
    #|  <aside>
    #|    <section class="panel" aria-labelledby="room-name">
    #|      <div class="flex"><span class="label" data-icon="speaker">房间音量</span><span class="spacer"></span><button class="icon" id="room-edit" data-icon="edit" aria-label="管理房间" title="管理房间"></button></div>
    #|      <h2 id="room-name">—</h2>
    #|      <div class="volume flex"><button class="icon" id="mute" data-icon="volume" aria-label="静音"></button><input type="range" id="volume" min="0" max="100" aria-label="房间音量"><output for="volume" id="level">—</output></div>
    #|      <div class="divider"></div>
    #|      <div class="flex"><h3>音箱 <span id="count"></span></h3><span class="spacer"></span><button id="assign" class="flat" data-icon="plus">管理</button></div>
    #|      <ul id="devices"></ul>
    #|      <div class="split"><button class="outline" data-icon="pair" id="pair">立体声配对</button><button class="outline" data-icon="mic" id="cal">延时校准</button></div>
    #|    </section>
    #|    <section class="extras panel">
    #|      <h3>曲库管理</h3>
    #|      <p id="analysis">尚未分析响度</p>
    #|      <div class="flex"><button class="flat" data-icon="wave" id="measure">分析响度</button><span class="spacer"></span><button id="stop" class="flat" data-icon="stop">停止播放</button></div>
    #|    </section>
    #|    <div class="version">MOONPLAY &nbsp; / &nbsp; <span id="revision"></span></div>
    #|  </aside>
    #|  </div>
    #|</main>
    #|<dialog id="sheet" aria-labelledby="heading"><form id="settings" method="dialog">
    #|  <div class="flex"><h2 id="heading"></h2><button type="button" class="icon" id="close" data-icon="close" aria-label="关闭"></button></div>
    #|  <div id="fields"></div><p id="error" role="alert"></p>
    #|  <div id="actions" class="flex"><span class="spacer"></span><button id="submit" type="submit" class="primary">保存</button></div>
    #|</form></dialog>
    #|<p id="toast" role="status"></p>
    #|<noscript>控制台需要浏览器启用 JavaScript。</noscript>
    #|</body></html>
  content
}
