///|
fn web_styles() -> String {
  let content =
    #|:root{
    #|  color-scheme:light;--ink:#152f28;--green:#16463c;--muted:#576961;--line:#dce1d9;--wash:#f5f5ef;--lime:#dcfa92;--white:#fff;
    #|  font:100%/1.55 -apple-system,BlinkMacSystemFont,"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;
    #|  background:var(--wash);color:var(--ink);accent-color:var(--green)
    #|}
    #|*{box-sizing:border-box}
    #|[hidden]{display:none!important}
    #|body,h1,h2,h3,p,ol,ul{margin:0}
    #|ol,ul{list-style:none;padding:0}
    #|button,input,select,textarea{font:inherit;color:inherit;min-width:0}
    #|button,.label,.signal,h1,.flex,.bar,.tabs,.caption,.progress,.transport-buttons,.search{display:flex;align-items:center;gap:.55rem}
    #|button{background:transparent;justify-content:center;font-size:.875rem;line-height:1.35;font-weight:600;min-height:2.6rem;padding:.5rem 1rem;border:0;border-radius:.75rem;cursor:pointer;white-space:nowrap}
    #|button:disabled{opacity:.45;cursor:default}
    #|button:hover:enabled{background:#e4ebe2}
    #|button:active:enabled{filter:brightness(.93)}
    #|svg,.icon{flex:none}
    #|svg{width:1.18rem;height:1.18rem;vertical-align:middle}
    #|.icon{width:2.7rem;height:2.7rem;padding:0;position:relative}
    #|.flat{padding-inline:.55rem;color:var(--green)}
    #|.outline{background:#fff;border:1px solid var(--line)}
    #|.primary{background:var(--green);color:white}
    #|.primary:hover:enabled{background:#235f4e}
    #|.danger{color:#a73729}
    #|.spacer{flex:1}
    #|.muted,p,.small{color:var(--muted);font-size:.875rem}
    #|h2{font-size:1.45rem;letter-spacing:-.035em;line-height:1.25;overflow-wrap:anywhere}
    #|h3,.tabs button[data-pane]{font-size:1.05rem}
    #|h3 span,.tabs button span{font-size:.8125rem;margin-left:.25rem;color:var(--muted)}
    #|.wrap{width:min(78rem,92%);margin-inline:auto}
    #|header{border-bottom:1px solid #d9ded5}
    #|header .wrap{height:4.9rem}
    #|h1{font:730 1.5rem/1 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;letter-spacing:-.06em}
    #|h1 svg{width:2rem;height:2rem}
    #|.signal{font-size:.8rem;color:#40574f;margin-right:.6rem}
    #|.signal:before{content:"";background:#b78033;width:.52rem;aspect-ratio:1;border-radius:50%}
    #|.signal.ok:before{background:#238151;box-shadow:0 0 0 4px #237c4e16}
    #|.bar{justify-content:space-between;margin-block:1.3rem}
    #|nav{display:flex;gap:.45rem;overflow:auto;scrollbar-width:thin}
    #|nav button{font-size:.95rem;border-radius:3rem;padding:.6rem 1.25rem}
    #|nav button[aria-pressed=true]{background:var(--green);color:white}
    #|.layout{display:grid;grid-template-columns:minmax(0,2.14fr) minmax(19rem,1fr);gap:1.45rem;align-items:start;padding-bottom:max(3rem,env(safe-area-inset-bottom))}
    #|.left,aside{display:grid;gap:1.4rem;min-width:0}
    #|.left{grid-template-columns:100%}
    #|section{background:var(--white);border:1px solid #e0e4dc;border-radius:1.45rem;min-width:0}
    #|.now{display:grid;grid-template-columns:minmax(9.75rem,37%) minmax(0,1fr);gap:clamp(1.2rem,2.7vw,2.75rem);padding:clamp(1.4rem,2.8vw,2.45rem);border:0;background:#143f36;color:#fff;align-items:center}
    #|.cover{aspect-ratio:1;position:relative}
    #|.cover svg,.cover img{border-radius:.85rem;display:block;width:100%;height:100%;object-fit:cover;position:absolute;inset:0;box-shadow:0 12px 29px #011c1742}
    #|.transport{min-width:0}
    #|.caption{font-size:.77rem;color:var(--lime);letter-spacing:.06em}
    #|.caption #codec{letter-spacing:.03em;font-size:.72rem;color:#c6d8cb}
    #|.caption .flat{color:#e4eee7;margin-right:-.5rem}
    #|.now button:hover:enabled{background:#ffffff20}
    #|.song{margin-block:.65rem 1.35rem}
    #|.song h2{font-size:clamp(1.6rem,1rem + 1.4vw,2.2rem);line-height:1.35;letter-spacing:-.035em}
    #|.song p{color:#cbd9d2;font-size:.94rem;margin-top:.35rem}
    #|.song h2,.song p,.truncate{white-space:nowrap;text-overflow:ellipsis;overflow:hidden}
    #|.progress,.volume,.columns,.time,output{font-variant-numeric:tabular-nums}
    #|.progress{font-size:.77rem;color:#e3eee7}
    #|input[type=range]{flex:1;cursor:pointer;width:100%;margin:0;height:2rem}
    #|input[type=range]:disabled{cursor:default;opacity:.5}
    #|#seek{accent-color:var(--lime)}
    #|.transport-buttons{justify-content:space-between;margin-top:.65rem}
    #|.transport-buttons button[aria-pressed=true]{color:var(--lime);background:#ffffff14}
    #|.transport-buttons svg{width:1.34rem;height:1.34rem}
    #|#play{width:3.85rem;height:3.85rem;background:var(--lime);color:var(--green);border-radius:50%}
    #|#play:hover:enabled{background:#edffbd}
    #|#play svg{width:1.8rem;height:1.8rem}
    #|#repeat.one:after{content:"1";font-size:.62rem;position:absolute}
    #|.music,.panel{padding:1.12rem 1.5rem 1.4rem}
    #|.tabs{gap:1.35rem;border-bottom:1px solid var(--line)}
    #|.tabs button[data-pane]{color:var(--muted);padding:.5rem 0 .8rem;min-height:3.1rem;border-radius:0;border-bottom:3px solid transparent}
    #|.tabs button[data-pane][aria-pressed=true]{color:var(--ink);border-color:var(--green)}
    #|.tabs .flat{margin:-.4rem -.6rem 0 0}
    #|.tools{margin:1.1rem 0}
    #|.search{min-width:0;flex:1;background:#f3f5f0;border-radius:.8rem;padding:0 .85rem;color:var(--muted)}
    #|.search input{width:100%;padding:0;border:0;background:none;height:2.75rem;font-size:.95rem;color:var(--ink)}
    #|.columns,.row{display:grid;grid-template-columns:minmax(0,1.7fr) minmax(0,1fr) 3rem 5.5rem;gap:.85rem;align-items:center;text-align:left}
    #|.columns{font-size:.75rem;color:var(--muted);padding:.15rem 0 .5rem}
    #|.row,.item{padding:.52rem 0;border-top:1px solid #e8ece5}
    #|.row .cell{display:flex;min-width:0;justify-content:flex-start;text-align:left;color:var(--ink);padding:.25rem .2rem;white-space:normal;gap:.85rem}
    #|.cell strong,.cell small,.info strong,.info small{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
    #|.cell small,.info small,.row>span{font-size:.8rem;color:var(--muted);font-weight:400}
    #|.row .actions{gap:.15rem;justify-content:flex-end}
    #|.tile{flex:none;width:2.7rem;height:2.7rem;display:grid;place-items:center;border-radius:.52rem;color:var(--green);background:#e2ecd9;overflow:hidden}
    #|.tile img{width:100%;height:100%;object-fit:cover;grid-area:1/1}
    #|.tile>svg{grid-area:1/1}
    #|.row:nth-child(3n+2) .tile{background:#f6dccd;color:#74472d}
    #|.row:nth-child(3n) .tile{background:#dfe5f7;color:#40477b}
    #|.row.selected .tile{background:var(--green);color:var(--lime)}
    #|#pages{margin-top:.75rem}
    #|.item{gap:.25rem;min-width:0}
    #|.info{min-width:0;flex:1;text-align:left;justify-content:start;display:block;white-space:normal;padding:.35rem}
    #|.item[aria-current=true] .info,.row.selected strong{color:#1e6353}
    #|.item[aria-current=true] .info{background:#ecf5da}
    #|.empty{display:grid;justify-items:center;text-align:center;gap:.6rem;padding:1.65rem .8rem;color:var(--muted);font-size:.88rem}
    #|.empty svg{width:2rem;height:2rem;stroke-width:1.35}
    #|.empty strong{color:var(--ink);font-size:1rem}
    #|.panel{padding:1.3rem 1.55rem}
    #|.panel .label{font-size:.85rem;color:var(--muted)}
    #|.panel h2{font-size:1.7rem;margin:.3rem 0 .85rem}
    #|.volume{margin-inline:-.55rem 0;gap:.85rem}
    #|.volume output{min-width:2rem;text-align:right}
    #|.divider{border-top:1px solid var(--line);margin:1.2rem 0 .8rem}
    #|#devices{padding-bottom:1rem}
    #|#devices .item{border-top:0}
    #|#devices .item+.item{border-top:1px solid var(--line)}
    #|.split{display:grid;grid-template-columns:1fr 1fr;gap:.5rem}
    #|.split button{padding-inline:.35rem}
    #|.extras p{margin:.9rem 0 .4rem}
    #|.extras .flex{margin-inline:-.55rem}
    #|.version{text-align:center;font:600 .68rem/1.6 ui-monospace,monospace;letter-spacing:.14em;color:#62756a}
    #|.skip{position:absolute;left:-100rem}
    #|.skip:focus{left:1rem;top:1rem;background:var(--white);padding:1rem;z-index:1}
    #|:focus-visible{outline:3px solid #1281c0;outline-offset:2px}
    #|.now :focus-visible{outline-color:#fff}
    #|dialog{border:0;border-radius:1.35rem;box-shadow:0 20px 120px #0f2b2326;width:min(29rem,92%);max-width:none;padding:0;color:var(--ink);max-height:90vh;max-height:90dvh;overscroll-behavior:contain}
    #|dialog::backdrop{background:#0d251f80}
    #|#settings{padding:1.5rem}
    #|#settings h2{flex:1}
    #|#fields{display:grid;gap:1rem;margin-block:1.4rem}
    #|#fields label{font-size:.9rem;display:grid;gap:.4rem;overflow-wrap:anywhere}
    #|#fields :is(input:not([type=range],[type=checkbox]),select,textarea){width:100%;border:1px solid #bccac0;padding:.65rem;border-radius:.65rem;background:white;font-size:1rem}
    #|#fields textarea{min-height:7rem;resize:vertical}
    #|#fields label.check{display:flex;align-items:center;gap:.6rem;min-height:2.65rem}
    #|input[type=checkbox]{width:1.25rem;height:1.25rem}
    #|#fields .flex{flex-wrap:wrap}
    #|#fields p{overflow-wrap:anywhere}
    #|#actions{margin-top:1.25rem}
    #|#error{color:#ab2d23}
    #|#toast:not(:empty){position:fixed;bottom:1.25rem;left:50%;translate:-50% 0;max-width:90%;border-radius:1rem;background:#102e26;color:white;padding:.8rem 1.4rem;box-shadow:0 8px 38px #13392f25}
    #|@media(max-width:64rem){
    #|  .layout{grid-template-columns:100%}
    #|  aside{grid-template-columns:repeat(2,minmax(0,1fr));align-items:start}
    #|  .version{grid-column:1/-1}
    #|  .now{grid-template-columns:30% minmax(0,1fr)}
    #|  .left{display:contents}
    #|  .layout>.now{order:0}
    #|  aside{order:1}
    #|  .music{order:2}
    #|}
    #|@media(max-width:43rem){
    #|  .wrap{width:94%}
    #|  header .wrap{height:4rem}
    #|  .bar{margin-block:.85rem}
    #|  h1{font-size:1.25rem}
    #|  .now{grid-template-columns:4.8rem minmax(0,1fr);padding:1.1rem;gap:.75rem 1rem}
    #|  .transport{display:contents}
    #|  .caption{grid-area:1/2;align-self:start;min-height:1.5rem}
    #|  .caption button{min-height:1.6rem;font-size:.8rem}
    #|  .caption #codec{display:none}
    #|  .song{grid-area:1/2;align-self:end;min-width:0;margin:2rem 0 0}
    #|  .song h2{font-size:1.2rem}
    #|  .song p{font-size:.8125rem;margin-top:.15rem}
    #|  .progress,.transport-buttons{grid-column:1/-1}
    #|  .transport-buttons{margin-top:0}
    #|  #play{width:3.2rem;height:3.2rem}
    #|  aside,.layout{gap:.85rem}
    #|  aside{display:contents}
    #|  aside .panel{order:1}
    #|  .extras.panel{order:3}
    #|  .version{order:4}
    #|  .music,.panel{padding:1rem}
    #|  .panel h2{font-size:1.2rem;margin:.15rem 0}
    #|  .divider{margin:.6rem 0 .3rem}
    #|  #devices{padding-bottom:.5rem}
    #|  #devices .empty{padding:.25rem 0 .85rem;justify-items:start;text-align:left;font-size:.8rem}
    #|  #devices .empty svg,#devices .empty strong{display:none}
    #|  .tabs{gap:.75rem}
    #|  .tabs button[data-pane]{font-size:.92rem}
    #|  .tabs .flat{font-size:0;gap:0}
    #|  .tabs .flat svg{width:1.3rem;height:1.3rem}
    #|  .tools{gap:.35rem}
    #|  .tools button.primary{padding-inline:.8rem}
    #|  .tools .primary svg,.columns,.row>.album,.item>.tile{display:none}
    #|  .search input{font-size:1rem}
    #|  .row{grid-template-columns:minmax(0,1fr) 2.5rem 5.5rem;gap:.3rem}
    #|  .row .cell{gap:.45rem}
    #|  .row .time{font-size:.74rem}
    #|  .item{flex-wrap:wrap}
    #|  .item>.info{min-width:5.5rem}
    #|  button,.icon{min-height:2.75rem}
    #|}
    #|@media(max-width:24rem){
    #|  .tabs{gap:.45rem}
    #|  .row .tile{display:none}
    #|  .caption .flat{padding-inline:.28rem}
    #|  .panel,.music,.now{padding:.85rem}
    #|  .transport-buttons{gap:0}
    #|  .split{grid-template-columns:100%}
    #|  .bar .flat{font-size:.8rem}
    #|}
    #|@media(forced-colors:active){button{border:1px solid ButtonText}button[aria-pressed=true]{outline:2px solid Highlight}}
  content
}
