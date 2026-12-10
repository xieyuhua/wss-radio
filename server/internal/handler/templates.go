package handler

import (
	"html/template"
	"net/url"
)

func urlQueryEscape(s string) string { return url.QueryEscape(s) }

const sharedStyle = `
*{box-sizing:border-box}
body{font-family:'Segoe UI','Microsoft YaHei',system-ui,sans-serif;margin:0;background:#f3f4f6;color:#111827}
a{color:#2563eb;text-decoration:none}
.wrap{max-width:1080px;margin:0 auto;padding:28px 20px}
.top{display:flex;align-items:center;justify-content:space-between;margin-bottom:20px}
.top h1{font-size:20px;margin:0}
.card{background:#fff;border-radius:14px;box-shadow:0 4px 20px rgba(15,23,42,.06);padding:22px;margin-bottom:20px}
.grid{display:grid;grid-template-columns:1.1fr .9fr;gap:20px}
label{display:block;font-size:13px;color:#6b7280;margin:12px 0 6px}
input,textarea,select{width:100%;padding:10px 12px;border:1px solid #d1d5db;border-radius:9px;font-size:14px;background:#fff;font-family:inherit;line-height:1.4}
textarea{min-height:90px;resize:vertical}
/* Select needs an explicit height/line-height: the native control otherwise
   ignores padding on some browsers, clipping the text or arrow. */
select{height:42px;line-height:1.4;padding:0 12px;appearance:auto;vertical-align:middle}
button{padding:11px 18px;border:0;border-radius:9px;background:#2563eb;color:#fff;font-size:14px;cursor:pointer}
button:hover{background:#1d4ed8}
button.danger{background:#dc2626;padding:7px 12px;font-size:12px}
button.danger:hover{background:#b91c1c}
.msg{display:flex;justify-content:space-between;gap:14px;padding:14px 0;border-bottom:1px solid #e5e7eb}
.msg:last-child{border-bottom:0}
.msg h3{margin:0 0 4px;font-size:15px}
.msg p{margin:0;color:#4b5563;font-size:13px;white-space:pre-wrap}
.meta{color:#9ca3af;font-size:12px;margin-top:6px}
.tag{display:inline-block;background:#eef2ff;color:#4338ca;border-radius:999px;padding:2px 9px;font-size:11px;margin-left:6px}
.notice{padding:10px 14px;border-radius:9px;margin-bottom:16px;font-size:13px}
.notice.ok{background:#ecfdf5;color:#047857}
.notice.err{background:#fef2f2;color:#b91c1c}
.stat{display:flex;gap:14px;margin-bottom:18px;flex-wrap:wrap}
.stat .box{flex:1;min-width:150px;background:#fff;border-radius:12px;padding:16px 18px;box-shadow:0 4px 20px rgba(15,23,42,.06)}
.stat .num{font-size:26px;font-weight:700;color:#111827}
.stat .lbl{font-size:12px;color:#9ca3af;margin-top:2px}
table{width:100%;border-collapse:collapse;font-size:13px}
th,td{text-align:left;padding:9px 8px;border-bottom:1px solid #f1f5f9}
th{color:#9ca3af;font-weight:600;font-size:12px}
.dot{display:inline-block;width:8px;height:8px;border-radius:50%;background:#16a34a;margin-right:6px}
.bar{height:6px;border-radius:4px;background:#e5e7eb;overflow:hidden;min-width:90px}
.bar>i{display:block;height:100%;background:#2563eb}
.empty{color:#9ca3af;font-size:13px;padding:10px 0}
.login{max-width:380px;margin:12vh auto}
.login h1{text-align:center;font-size:20px;margin-bottom:6px}
.login .sub{text-align:center;color:#9ca3af;font-size:13px;margin-bottom:18px}
@media(max-width:820px){.grid{grid-template-columns:1fr}}
`

var adminLoginTmpl = template.Must(template.New("login").Parse(`<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>推送管理后台 · 登录</title>
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>` + sharedStyle + adminNavStyle + `</style></head>
<body><div class="login card">
<h1>推送管理后台</h1><div class="sub">wss-radio 消息推送</div>
{{if .Error}}<div class="notice err">{{.Error}}</div>{{end}}
<form method="post" action="/admin/login">
<label>用户名</label><input name="username" autocomplete="username" required>
<label>密码</label><input name="password" type="password" autocomplete="current-password" required>
<div style="margin-top:18px"><button style="width:100%">登录</button></div>
</form></div></body></html>`))

var adminDashboardTmpl = template.Must(template.New("dash").Funcs(template.FuncMap{
	"add": func(a, b int) int { return a + b },
	"sub": func(a, b int) int { return a - b },
}).Parse(`<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>推送管理后台</title>
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>` + sharedStyle + adminNavStyle + `</style></head>
<body><div class="wrap">
<div class="top">
  <h1>推送管理后台</h1>
  <div>{{.AdminName}} · <form method="post" action="/admin/logout" style="display:inline"><button class="danger">退出</button></form></div>
</div>
{{if .Notice}}<div class="notice ok">{{.Notice}}</div>{{end}}
{{if .Error}}<div class="notice err">{{.Error}}</div>{{end}}
` + adminNav + `

<div class="stat">
  <div class="box"><div class="num">{{.OnlineCount}}</div><div class="lbl">在线客户端</div></div>
  <div class="box"><div class="num">{{.Total}}</div><div class="lbl">累计推送</div></div>
</div>

<div class="grid">
  <div class="card">
    <h2 style="margin-top:0;font-size:17px"><span class="dot"></span>在线列表（{{.OnlineCount}}）</h2>
    {{if .Online}}
    <table>
      <tr><th>用户</th><th>客户端</th><th>来源</th><th>连接时间</th></tr>
      {{range .Online}}
      <tr>
        <td>{{if .Email}}{{.Email}}{{else}}用户 {{.UserID}}{{end}}</td>
        <td style="color:#9ca3af;font-size:12px">{{.ClientID}}</td>
        <td>{{.Remote}}</td>
        <td>{{.Connected}}</td>
      </tr>
      {{end}}
    </table>
    {{else}}<div class="empty">暂无在线客户端。App 打开并登录后会在此显示。</div>{{end}}
  </div>
  <div class="card">
    <h2 style="margin-top:0;font-size:17px">到达率统计</h2>
    {{if .Deliveries}}
    <table>
      <tr><th>消息</th><th>送达/在线</th><th>到达率</th><th>时间</th></tr>
      {{range .Deliveries}}
      <tr>
        <td>#{{.MessageID}} {{.Title}}</td>
        <td>{{.Recipients}} / {{.Online}}</td>
        <td><div style="display:flex;align-items:center;gap:8px"><div class="bar"><i style="width:{{.Rate}}%"></i></div>{{.Rate}}%</div></td>
        <td>{{.SentAt}}</td>
      </tr>
      {{end}}
    </table>
    {{else}}<div class="empty">暂无推送记录。广播推送后这里显示当时的在线/送达数。</div>{{end}}
  </div>
</div>

<div class="grid">
  <div class="card">
    <h2 style="margin-top:0;font-size:17px">发送推送</h2>
    <form method="post" action="/admin/messages">
      <label>标题</label><input name="title" maxlength="120" required placeholder="例如：新功能上线">
      <label>内容</label><textarea name="body" maxlength="1000" placeholder="推送正文"></textarea>
      <label>点击跳转页面</label>
      <select name="target_screen">
        <option value="message">消息列表</option>
        <option value="recordings">我的录音</option>
        <option value="player">播放页</option>
      </select>
      <label>跳转目标 ID（播放页填录音 ID，可留空）</label>
      <input name="target_id" placeholder="recording id">
      <label>接收人（用户 ID，0 = 全部用户）</label>
      <input name="recipient_id" value="0" type="number" min="0">
      <div style="margin-top:18px"><button>推送到 MQTT</button></div>
    </form>
  </div>
  <div class="card">
    <h2 style="margin-top:0;font-size:17px">推送记录（共 {{.Total}}）</h2>
    {{range .Items}}
    <div class="msg">
      <div>
        <h3>{{.Title}}<span class="tag">{{if eq .RecipientID 0}}全体{{else}}用户 {{.RecipientID}}{{end}}</span><span class="tag">{{.TargetScreen}}</span></h3>
        <p>{{.Body}}</p>
        <div class="meta">#{{.ID}} · {{.CreatedAt.Format "2006-01-02 15:04"}}</div>
      </div>
      <form method="post" action="/admin/messages/{{.ID}}/delete" onsubmit="return confirm('删除这条推送记录？')">
        <button class="danger">删除</button>
      </form>
    </div>
    {{else}}
    <p style="color:#9ca3af">暂无推送记录</p>
    {{end}}
    <div style="margin-top:14px">
      {{if gt .Page 1}}<a href="/admin?page={{sub .Page 1}}">« 上一页</a>{{end}}
      {{if .HasNext}}<a href="/admin?page={{add .Page 1}}" style="margin-left:14px">下一页 »</a>{{end}}
    </div>
  </div>
</div></div></body></html>`))
