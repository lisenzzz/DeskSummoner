/* SummonPing · 桌面直接点选 · demo data (simulated display 1440×900, menu bar 25, Dock bottom). */
(function () {
  const IC = n => `../assets/icons/${n}.png`;
  /* order requested for the card marks: 融合、同调、超量、仪式、连接、通常、上级、苏生 */
  const ORDER = ['fusion', 'synchro', 'xyz', 'ritual', 'link', 'normal', 'tribute', 'revive'];
  /* name + selection energy colours (core = bright highlight, edge = type colour, deep = contrast line for light wallpapers) */
  const TYPES = {
    fusion:  { name: '融合', core: '#F1E4FF', edge: '#B48AE6', deep: '#5B2F92' },
    synchro: { name: '同调', core: '#FFFFFF', edge: '#DCE6F7', deep: '#4B5568' },
    xyz:     { name: '超量', core: '#FFF4CF', edge: '#E2BF6A', deep: '#3A2A08' },
    ritual:  { name: '仪式', core: '#E4EEFF', edge: '#7EA9EC', deep: '#1D4C9C' },
    link:    { name: '连接', core: '#E2F0FF', edge: '#6FA9F2', deep: '#153F80' },
    normal:  { name: '通常', core: '#FFF3CC', edge: '#E9C766', deep: '#6B4E06' },
    tribute: { name: '上级', core: '#FFE6D2', edge: '#F09A5A', deep: '#7A3510' },
    revive:  { name: '苏生', core: '#DDFFF4', edge: '#4CC6A6', deep: '#0B5B47' },
  };
  const APPS = {
    safari: { name: 'Safari', icon: IC('safari') }, notes: { name: '备忘录', icon: IC('notes') }, code: { name: '代码', icon: IC('code') },
    claude: { name: 'Claude', icon: IC('claude') }, chat: { name: '聊天', icon: IC('chat') }, video: { name: '视频', icon: IC('video') },
    preview: { name: '预览', icon: IC('preview') }, terminal: { name: '终端', icon: IC('terminal') }, mail: { name: '邮件', icon: IC('mail') },
    calendar: { name: '日历', icon: IC('calendar') }, xcode: { name: 'Xcode', icon: IC('ide') },
  };
  /* visible windows (z: later = front). The demo content is generic so the desktop stays recognisable. */
  const WINDOWS = [
    { id: 'v1',  app: 'video',   title: '发布会回放',              r: [40, 48, 440, 250] },
    { id: 's1',  app: 'safari',  title: 'URL Standard — WHATWG',   r: [520, 48, 400, 250] },
    { id: 's2',  app: 'safari',  title: '发布计划 · 设计评审',      r: [960, 48, 440, 270] },
    { id: 'n1',  app: 'notes',   title: '会议纪要 10/18',          r: [40, 330, 340, 290] },
    { id: 'ch1', app: 'chat',    title: '产品组',                  r: [980, 345, 400, 200] },
    { id: 'c1',  app: 'code',    title: 'main.swift — SummonPing', r: [930, 570, 460, 240] },
    { id: 'p1',  app: 'preview', title: '截图 19.20.png',          r: [430, 600, 360, 200] },
  ];
  /* Dock: apps are targets (running or not); folder and trash are not */
  const DOCK = [
    { id: 'safari' }, { id: 'notes' }, { id: 'code' }, { id: 'claude' }, { id: 'chat' }, { id: 'video' }, { id: 'preview' },
    { id: 'terminal' }, { id: 'mail' }, { id: 'calendar' }, { id: 'xcode' }, { sep: true }, { id: 'downloads', kind: 'folder', name: '下载', icon: IC('folder') }, { id: 'trash', kind: 'trash', name: '废纸篓', icon: IC('trash') },
  ];
  window.SPD = { ORDER, TYPES, APPS, WINDOWS, DOCK, IC, SCREEN: { w: 1440, h: 900, menubar: 25 } };
})();
