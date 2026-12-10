package handler

import (
	"fmt"
	"html/template"
)

const adminNav = `
<div class="nav">
  <a href="/admin">推送</a>
  <a href="/admin/users">用户</a>
  <a href="/admin/recordings">录音</a>
</div>`

const adminNavStyle = `
.nav{display:flex;gap:8px;margin-bottom:18px;overflow-x:auto}
.nav a{padding:8px 14px;border-radius:9px;background:#fff;font-size:13px;color:#374151;box-shadow:0 2px 8px rgba(15,23,42,.05);white-space:nowrap}
.nav a:hover{background:#eef2ff;color:#2563eb}
`

// mobileStyle makes tables collapse into stacked cards on narrow screens and
// adds the small action buttons used by the recording list.
const mobileStyle = `
.pill{display:inline-block;font-size:12px;padding:2px 8px;border-radius:999px}
.pill.ready{background:#ecfdf5;color:#047857}
.pill.failed{background:#fef2f2;color:#b91c1c}
.pill.transcoding,.pill.uploading{background:#eff6ff;color:#1d4ed8}
.mini{display:inline-block;padding:6px 12px;border-radius:8px;background:#2563eb;color:#fff;font-size:12px;border:0;cursor:pointer;margin-right:6px}
.mini:hover{background:#1d4ed8}
.mini.dl{background:#eef2ff;color:#4338ca}
.pager{display:flex;gap:16px;margin-top:14px}
.meta{color:#9ca3af;font-size:12px}
@media(max-width:720px){
  .wrap{padding:16px 12px}
  .top{flex-wrap:wrap;gap:10px;align-items:flex-start}
  .top h1{font-size:17px}
  .grid{grid-template-columns:1fr}
  .card{padding:16px;border-radius:12px}
  table,thead,tbody,tr,td{display:block;width:100%}
  thead{display:none}
  tbody tr{border:1px solid #eef2f7;border-radius:12px;margin-bottom:12px;padding:6px 10px}
  tbody td{display:flex;justify-content:space-between;gap:12px;border-bottom:0;padding:7px 2px;text-align:right}
  tbody td::before{content:attr(data-label);color:#9ca3af;font-size:12px;text-align:left;flex:0 0 auto}
  tbody td.empty{display:block;text-align:center}
  td[data-label="操作"]{justify-content:flex-end;padding-top:10px}
  .stat{flex-direction:column}
  .stat .box{min-width:0}
}
`

var adminUsersTmpl = template.Must(template.New("users").Funcs(template.FuncMap{
	"add": func(a, b int) int { return a + b },
	"sub": func(a, b int) int { return a - b },
	"mb":  func(b int64) string { return fmtMB(b) },
	"dur": func(ms int64) string { return fmtDuration(ms) },
}).Parse(`<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>用户管理</title>
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>` + sharedStyle + adminNavStyle + mobileStyle + `</style></head>
<body><div class="wrap">
<div class="top"><h1>用户列表（共 {{.Total}}）</h1>
<div>{{.AdminName}} · <form method="post" action="/admin/logout" style="display:inline"><button class="danger">退出</button></form></div></div>
` + adminNav + `
<div class="card">
<table>
<thead><tr><th>ID</th><th>邮箱</th><th>录音数</th><th>可播放</th><th>总时长</th><th>总大小</th><th>注册时间</th></tr></thead>
<tbody>
{{range $i, $u := .Users}}
<tr>
  <td data-label="ID">{{$u.ID}}</td>
  <td data-label="邮箱"><a href="/admin/users/{{$u.ID}}/recordings">{{$u.Email}}</a></td>
  <td data-label="录音数">{{with index $.Stats $i}}{{.Recordings}}{{else}}0{{end}}</td>
  <td data-label="可播放">{{with index $.Stats $i}}{{.Ready}}{{else}}0{{end}}</td>
  <td data-label="总时长">{{with index $.Stats $i}}{{dur .TotalMillis}}{{else}}-{{end}}</td>
  <td data-label="总大小">{{with index $.Stats $i}}{{mb .TotalBytes}}{{else}}-{{end}}</td>
  <td data-label="注册时间" style="color:#9ca3af;font-size:12px">{{$u.CreatedAt.Format "2006-01-02 15:04"}}</td>
</tr>
{{else}}
<tr><td colspan="7" class="empty">暂无用户</td></tr>
{{end}}
</tbody>
</table>
<div class="pager">
{{if gt .Page 1}}<a href="/admin/users?page={{sub .Page 1}}">« 上一页</a>{{end}}
{{if .HasNext}}<a href="/admin/users?page={{add .Page 1}}" style="margin-left:14px">下一页 »</a>{{end}}
</div>
</div></div></body></html>`))

var adminUserRecordingsTmpl = template.Must(template.New("urecs").Funcs(template.FuncMap{
	"add": func(a, b int) int { return a + b },
	"sub": func(a, b int) int { return a - b },
	"mb":  func(b int64) string { return fmtMB(b) },
	"dur": func(ms int64) string { return fmtDuration(ms) },
	"email": func(emails map[uint64]string, uid uint64) string {
		if e, ok := emails[uid]; ok {
			return e
		}
		return ""
	},
}).Parse(`<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>录音列表</title>
<meta name="viewport" content="width=device-width,initial-scale=1">
<style>` + sharedStyle + adminNavStyle + mobileStyle + `</style></head>
<body><div class="wrap">
<div class="top"><h1>录音列表 · {{.Email}}（共 {{.Total}}）</h1>
<div>{{.AdminName}} · <form method="post" action="/admin/logout" style="display:inline"><button class="danger">退出</button></form></div></div>
` + adminNav + `
<div class="card">
<table>
<thead><tr><th>标题</th>{{if .All}}<th>用户</th>{{end}}<th>状态</th><th>时长</th><th>大小</th><th>操作</th></tr></thead>
<tbody>
{{range .Items}}
<tr>
  <td data-label="标题">{{.Title}}</td>
  {{if $.All}}<td data-label="用户" style="font-size:12px">{{email $.Emails .UserID}}</td>{{end}}
  <td data-label="状态"><span class="pill {{.Status}}">{{.Status}}</span></td>
  <td data-label="时长">{{dur .DurationMs}}</td>
  <td data-label="大小">{{mb .SizeBytes}}</td>
  <td data-label="操作">
    {{if eq .Status "ready"}}
    <button class="mini" onclick="playAudio('{{.ID}}', this)">播放</button>
    <a class="mini dl" href="/admin/recordings/{{.ID}}/audio?download=1">下载</a>
    {{else}}<span class="meta">—</span>{{end}}
  </td>
</tr>
{{else}}
<tr><td colspan="6" class="empty">暂无录音</td></tr>
{{end}}
</tbody>
</table>
<div class="pager">
{{if gt .Page 1}}<a href="?page={{sub .Page 1}}">« 上一页</a>{{end}}
{{if .HasNext}}<a href="?page={{add .Page 1}}">下一页 »</a>{{end}}
</div>
</div>
<audio id="player" controls style="width:100%;margin-top:16px;display:none"></audio>
</div>
<script>
function playAudio(id, btn){
  var p=document.getElementById('player');
  p.src='/admin/recordings/'+id+'/audio';
  p.style.display='block';
  p.play();
  btn.blur();
}
</script>
</body></html>`))

func fmtMB(bytes int64) string {
	if bytes == 0 {
		return "-"
	}
	return fmt.Sprintf("%.1f MB", float64(bytes)/1024/1024)
}

func fmtDuration(ms int64) string {
	if ms <= 0 {
		return "-"
	}
	total := ms / 1000
	return fmt.Sprintf("%d:%02d", total/60, total%60)
}
