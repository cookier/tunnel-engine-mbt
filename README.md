# tunnel-engine-mbt

SSH 隧道编排库(MoonBit 实现)。

负责隧道运行时的编排逻辑,不绑定任何 UI 或应用框架:

- `Server` / `Rule` 配置模型:SSH 服务器与转发规则(本地 `-L`、远程 `-R`、动态 SOCKS5 `-D`)
- 每服务器一条共享连接的生命周期管理:退避重连策略、状态迁移与操作日志
- 规则启停编排:同服务器的规则自动复用同一条连接,最后一条规则停止时连接随之释放
- 事件回调是唯一的出站通知通道(`Conn` / `Rule` / `Log` 三类)

SSH 传输不直接实现,通过 `Dialer` / `SshClient` trait 注入:生产环境接入真实 SSH 实现,测试注入替身。凭据等敏感信息不进入配置结构,由宿主程序在连接时解析后交给 `Dialer`。

## 用法

```moonbit
// 1) 接线:传输层(Dialer)与事件回调由宿主注入。
//    FailingDialer 是内置占位实现,生产环境换成真实 SSH 拨号器。
let mgr = Manager::new(FailingDialer::new(), fn(event) {
  // event.kind : Conn / Rule / Log —— 连接生命周期 / 规则生命周期 / 操作日志
  // event.state: "starting" / "connected" / "reconnecting" / "stopped" / ...
})
```

```moonbit
// 2) 声明服务器与转发规则
let server : Server = {
  id: "bastion",
  name: "bastion",
  host: "203.0.113.10",
  port: 22,
  user: "ops",
  auth: Key,
  key_path: "~/.ssh/id_ed25519",
}
let rule : Rule = {
  id: "db",
  server_id: "bastion",
  name: "db",
  mode: Local,
  local_host: "",        // 空 = 127.0.0.1
  local_port: 15432,     // 0 = 由系统自动分配
  remote_host: "db.internal",
  remote_port: 5432,
  auto_start: false,
}
```

```moonbit
// 3) 启动 / 查询 / 停止
let _ = mgr.start_rule(server, rule)
mgr.is_rule_running("db")
mgr.stop_rule("db")
mgr.stop_all()
```

## 状态

开发中,接口未稳定,暂不建议生产依赖。

运行测试:

```sh
moon test
```

## 许可证

MIT
