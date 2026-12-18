import Foundation

extension CoreRegressionTests {
    static func testDevOpsAndNetCore() {
        // 1. #25 Docker & Compose
        precondition(DockerOutputParser.listContainersCommand.contains("docker ps -a --format"))
        let dockerPSOut = """
        a1b2c3d4e5f6\tweb-api\tnginx:1.25-alpine\tUp 3 hours\trunning\t0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp
        9f8e7d6c5b4a\tworker_1\tpython:3.12-slim\tExited (0) 2 hours ago\texited\t
        [Process exited with code 0]
        """
        let containers = DockerOutputParser.parseContainers(dockerPSOut)
        precondition(containers.count == 2)
        precondition(containers[0].id == "a1b2c3d4e5f6" && containers[0].name == "web-api" && containers[0].isRunning)
        precondition(containers[0].ports.contains("0.0.0.0:443->443/tcp"))
        precondition(containers[1].name == "worker_1" && !containers[1].isRunning && containers[1].ports.isEmpty)

        precondition(DockerOutputParser.isValidContainerIDOrName("web-api_1.0"))
        precondition(!DockerOutputParser.isValidContainerIDOrName("-flag"))
        precondition(!DockerOutputParser.isValidContainerIDOrName("web; rm -rf /"))
        precondition(!DockerOutputParser.isValidContainerIDOrName("web api"))
        precondition(!DockerOutputParser.isValidContainerIDOrName("web\nid"))
        precondition(!DockerOutputParser.isValidContainerIDOrName(String(repeating: "a", count: 129)))

        let startCmd = DockerOutputParser.buildContainerActionCommand(action: .start, container: "web-api")
        precondition(startCmd != nil && startCmd?.contains("timeout 30s docker start 'web-api'") == true)
        let stopCmd = DockerOutputParser.buildContainerActionCommand(action: .stop, container: "web-api")
        precondition(stopCmd != nil && stopCmd?.contains("docker stop 'web-api'") == true)
        let restartCmd = DockerOutputParser.buildContainerActionCommand(action: .restart, container: "web-api")
        precondition(restartCmd != nil && restartCmd?.contains("docker restart 'web-api'") == true)
        let logsLow = DockerOutputParser.buildContainerActionCommand(action: .logs(tail: 2), container: "web-api")
        precondition(logsLow != nil && logsLow?.contains("--tail 10 'web-api'") == true && logsLow?.contains("tail -c 524288") == true)
        let logsHigh = DockerOutputParser.buildContainerActionCommand(action: .logs(tail: 9999), container: "web-api")
        precondition(logsHigh != nil && logsHigh?.contains("--tail 500 'web-api'") == true)
        let composePsCmd = DockerOutputParser.buildContainerActionCommand(action: .composePs, container: nil)
        precondition(composePsCmd?.contains("docker compose ps") == true && composePsCmd?.contains("docker-compose ps") == true)
        let composeUpCmd = DockerOutputParser.buildContainerActionCommand(action: .composeUp, container: nil)
        precondition(composeUpCmd?.contains("docker compose up -d") == true && composeUpCmd?.contains("docker-compose up -d") == true)
        let composeDownCmd = DockerOutputParser.buildContainerActionCommand(action: .composeDown, container: nil)
        precondition(composeDownCmd?.contains("docker compose down") == true && composeDownCmd?.contains("docker-compose down") == true)
        precondition(DockerOutputParser.buildContainerActionCommand(action: .start, container: nil) == nil)
        precondition(DockerOutputParser.buildContainerActionCommand(action: .stop, container: "bad; id") == nil)

        // 2. #26 VPS Ops Dashboard
        for marker in [
            "===3012_OPS_UPTIME===",
            "===3012_OPS_DF===",
            "===3012_OPS_FREE===",
            "===3012_OPS_PORTS===",
            "===3012_OPS_SYSTEMD===",
            "===3012_OPS_PM2===",
            "===3012_OPS_END==="
        ] {
            precondition(VPSOpsParser.snapshotCommand.contains(marker))
        }

        let opsRaw = """
        ===3012_OPS_UPTIME===
         14:22:01 up 12 days,  3:45,  1 user,  load average: 0.42, 0.35, 0.28
        ===3012_OPS_DF===
        Filesystem     1024-blocks      Used Available Capacity Mounted on
        /dev/vda1         51475068  25737534  23100000      50% /
        /dev/vdb1        102400000  92160000  10240000      90% /mnt/my data
        ===3012_OPS_FREE===
                      total        used        free      shared  buff/cache   available
        Mem:     4294967296  2147483648  1073741824    16777216  1073741824  2147483648
        ===3012_OPS_PORTS===
        Netid State  Recv-Q Send-Q Local Address:Port Peer Address:Port Process
        tcp   LISTEN 0      4096   0.0.0.0:80         0.0.0.0:*         users:(("nginx",pid=900,fd=6))
        tcp   LISTEN 0      128    [::]:443           [::]:*            users:(("nginx",pid=900,fd=7))
        tcp   0      0      127.0.0.1:5432     0.0.0.0:*  LISTEN 412/postgres
        ===3012_OPS_SYSTEMD===
          nginx.service loaded active running A high performance web server
        ● broken.service loaded failed failed Broken worker
        ===3012_OPS_PM2===
        [PM2] Spawning PM2 daemon with pm2_home=/root/.pm2
        [{"name":"api-gateway","pid":3321,"pm2_env":{"status":"online","restart_time":2}}]
        ===3012_OPS_END===
        ===3012_OPS_SYSTEMD===
        ignored.service loaded active running Should not be parsed after END
        """
        let snap = VPSOpsParser.parseSnapshot(opsRaw)
        precondition(snap.loadAverage == "0.42, 0.35, 0.28")
        precondition(snap.disks.count == 2 && snap.disks[0].usedPercent == 50 && snap.disks[1].mountPoint == "/mnt/my data")
        precondition(snap.memory != nil && abs((snap.memory?.usedPercent ?? 0) - 50.0) < 0.01)
        precondition(snap.listeningPorts.count == 3)
        precondition(snap.listeningPorts[0].port == 80 && snap.listeningPorts[0].processName == "nginx")
        precondition(snap.listeningPorts[1].port == 443 && snap.listeningPorts[1].localAddress == "::")
        precondition(snap.listeningPorts[2].port == 5432 && snap.listeningPorts[2].processName == "postgres")
        precondition(snap.services.count == 3)
        precondition(snap.services.contains(where: { $0.manager == .systemd && $0.name == "nginx.service" && $0.isHealthy }))
        precondition(snap.services.contains(where: { $0.manager == .systemd && $0.name == "broken.service" && !$0.isHealthy }))
        precondition(snap.services.contains(where: { $0.manager == .pm2 && $0.name == "api-gateway" && $0.isHealthy }))
        precondition(!snap.services.contains(where: { $0.name == "ignored.service" }))

        precondition(VPSOpsParser.isValidServiceName("nginx@2.service"))
        precondition(!VPSOpsParser.isValidServiceName("-bad.service"))
        precondition(!VPSOpsParser.isValidServiceName("nginx; id"))
        let systemdRestart = VPSOpsParser.buildServiceActionCommand(manager: .systemd, serviceName: "nginx.service", action: .restart)
        precondition(systemdRestart != nil)
        precondition(systemdRestart?.contains("systemctl restart 'nginx.service'") == true)
        precondition(systemdRestart?.contains("sudo -n systemctl restart 'nginx.service'") == true)
        precondition(systemdRestart?.contains("$S") == false)
        precondition(VPSOpsParser.buildServiceActionCommand(manager: .pm2, serviceName: "api-gateway", action: .stop)?.contains("pm2 stop 'api-gateway'") == true)
        precondition(VPSOpsParser.buildServiceActionCommand(manager: .systemd, serviceName: "-bad", action: .restart) == nil)

        let sslCmd = VPSOpsParser.buildSSLCheckCommand(host: "api.example.com", port: 443)
        precondition(sslCmd != nil && sslCmd?.contains("timeout 10s openssl s_client -servername 'api.example.com' -connect 'api.example.com:443'") == true)
        precondition(sslCmd?.contains("openssl x509 -noout -dates -subject") == true)
        precondition(VPSOpsParser.buildSSLCheckCommand(host: "-bad.com", port: 443) == nil)
        precondition(VPSOpsParser.buildSSLCheckCommand(host: "a..b.com", port: 443) == nil)
        precondition(VPSOpsParser.buildSSLCheckCommand(host: "example.com; id", port: 443) == nil)
        precondition(VPSOpsParser.buildSSLCheckCommand(host: "example.com", port: 0) == nil)
        precondition(VPSOpsParser.buildSSLCheckCommand(host: "example.com", port: 70000) == nil)

        let certRaw = """
        notBefore=Feb  9 00:00:00 2026 GMT
        notAfter=May  9 23:59:59 2026 GMT
        subject=CN = api.example.com
        """
        // Deterministic reference dates around 2026-05-09T23:59:59Z (Unix 1778371199)
        let thirtyDaysBefore = Date(timeIntervalSince1970: 1778371199 - 30 * 86_400)
        let tenDaysBefore = Date(timeIntervalSince1970: 1778371199 - 10 * 86_400)
        let twoDaysAfter = Date(timeIntervalSince1970: 1778371199 + 2 * 86_400)

        let certHealthy = VPSOpsParser.parseSSLCertOutput(certRaw, host: "api.example.com", now: thirtyDaysBefore)
        precondition(certHealthy != nil && certHealthy?.daysRemaining == 30 && certHealthy?.isExpiringSoon == false && certHealthy?.isExpired == false)
        let certSoon = VPSOpsParser.parseSSLCertOutput(certRaw, host: "api.example.com", now: tenDaysBefore)
        precondition(certSoon != nil && certSoon?.daysRemaining == 10 && certSoon?.isExpiringSoon == true && certSoon?.isExpired == false)
        let certExpired = VPSOpsParser.parseSSLCertOutput(certRaw, host: "api.example.com", now: twoDaysAfter)
        precondition(certExpired != nil && (certExpired?.daysRemaining ?? 0) < 0 && certExpired?.isExpired == true && certExpired?.isExpiringSoon == true)
        // Impossible calendar dates must be rejected instead of rolling over
        let impossibleDateCert = "notAfter=Feb 31 23:59:59 2026 GMT\nsubject=CN = bad.example.com\n"
        precondition(VPSOpsParser.parseSSLCertOutput(impossibleDateCert, host: "bad.example.com", now: thirtyDaysBefore) == nil)

        // 3. #27 Multi-DB Studio over SSH
        precondition(!MultiDBQueryCore.isMutatingQuery("SELECT id, name FROM users WHERE note = 'DROP TABLE x';", engine: .postgres))
        precondition(!MultiDBQueryCore.isMutatingQuery("-- comment\nSHOW FULL TABLES;", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("DELETE FROM users WHERE id = 1;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 1; DROP TABLE users;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("UPDATE users SET active = false;", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("ALTER TABLE users ADD COLUMN role TEXT;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("TRUNCATE TABLE audit_log;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("INSERT INTO t VALUES (1);", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("CREATE TABLE t (id INT);", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("GRANT SELECT ON t TO app;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("REVOKE ALL ON t FROM app;", engine: .postgres))
        // SQL bypass resistances (MySQL executable comment, # comment, backslash quote, dollar quote, psql meta-command)
        precondition(MultiDBQueryCore.isMutatingQuery("/*! DROP TABLE users */", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("/*!50000 DROP TABLE users */", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("# don't\nDROP TABLE users;", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT '\\''; DROP TABLE users;", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT $$ ' $$; DROP TABLE users;", engine: .postgres))
        // PostgreSQL dialect-specific lexical cases (# operator, standard strings vs E'...', nested /* /* */ */)
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 1 # 2; DROP TABLE users;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT '\\'; DROP TABLE users; -- '", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT E'\\''; DROP TABLE users;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT /* outer /* inner */ still comment */ 1; DROP TABLE users;", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("\\! rm -rf /", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("SELECT 1;\n\\copy users TO '/tmp/x'", engine: .postgres))
        precondition(MultiDBQueryCore.isMutatingQuery("RENAME TABLE a TO b;", engine: .mysql))
        precondition(MultiDBQueryCore.isMutatingQuery("SET ROLE admin;", engine: .postgres))

        precondition(!MultiDBQueryCore.isMutatingQuery("GET session:42", engine: .redis))
        precondition(!MultiDBQueryCore.isMutatingQuery("SCAN 0 COUNT 100", engine: .redis))
        precondition(!MultiDBQueryCore.isMutatingQuery("MEMORY USAGE session:42", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("MEMORY PURGE", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("GETDEL session:42", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("JSON.DEL user:1", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("CUSTOM.WRITE foo bar", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("FLUSHALL", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("FLUSHDB", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("DEL session:42", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("UNLINK k1 k2", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("SHUTDOWN NOSAVE", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("CONFIG SET maxmemory 1gb", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("SLAVEOF NO ONE", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("REPLICAOF 127.0.0.1 6380", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("EVAL \"return 1\" 0", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("SCRIPT FLUSH", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("MIGRATE 10.0.0.2 6379 k 0 1000", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("RESTORE k 0 payload", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("SET k v", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("MSET a 1 b 2", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("HSET u name alice", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("LPUSH q item", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("RPUSH q item", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("SADD tags swift", engine: .redis))
        precondition(MultiDBQueryCore.isMutatingQuery("ZADD scores 100 alice", engine: .redis))

        let pgCfg = DBConnectionConfig(engine: .postgres, host: "127.0.0.1", port: 5432, database: "appdb", username: "appuser")
        let pgCmd = MultiDBQueryCore.buildQueryCommand(config: pgCfg, query: "SELECT id FROM users;", password: "p'w")
        precondition(pgCmd != nil)
        precondition(pgCmd?.contains("PGPASSWORD='p'\\''w' timeout 15s psql -v ON_ERROR_STOP=1") == true)
        precondition(pgCmd?.contains("$'\\t'") == false && pgCmd?.contains("printf '\\t'") == true)
        precondition(pgCmd?.contains("--pset=footer=off") == true && pgCmd?.contains("head -c 524288") == true && pgCmd?.contains("-eq 141") == true)
        precondition(MultiDBQueryCore.buildListTablesCommand(config: pgCfg, password: nil)?.contains("information_schema.tables") == true)
        // Whitespace-only username or database must be rejected
        precondition(MultiDBQueryCore.buildQueryCommand(config: DBConnectionConfig(engine: .postgres, host: "127.0.0.1", port: 5432, database: "   ", username: "appuser"), query: "SELECT 1;", password: nil) == nil)
        precondition(MultiDBQueryCore.buildQueryCommand(config: DBConnectionConfig(engine: .postgres, host: "127.0.0.1", port: 5432, database: "appdb", username: "   "), query: "SELECT 1;", password: nil) == nil)

        let myCfg = DBConnectionConfig(engine: .mysql, host: "127.0.0.1", port: 3306, database: "shop", username: "root")
        let myCmd = MultiDBQueryCore.buildQueryCommand(config: myCfg, query: "SELECT 1;", password: "secret")
        precondition(myCmd != nil && myCmd?.contains("MYSQL_PWD='secret' timeout 15s mysql --batch") == true)

        let rdCfg = DBConnectionConfig(engine: .redis, host: "127.0.0.1", port: 6379, database: "0", username: "")
        let rdCmd = MultiDBQueryCore.buildQueryCommand(config: rdCfg, query: "GET \"key; rm -rf /\"", password: "rpass")
        precondition(rdCmd != nil)
        precondition(rdCmd?.contains("REDISCLI_AUTH='rpass' timeout 15s redis-cli --no-auth-warning") == true)
        precondition(rdCmd?.contains("'GET' 'key; rm -rf /'") == true)
        // Reject unclosed quote, control chars, flag injection, bad host/port, oversized query
        precondition(MultiDBQueryCore.buildQueryCommand(config: rdCfg, query: "GET \"unclosed", password: nil) == nil)
        precondition(MultiDBQueryCore.buildQueryCommand(config: rdCfg, query: "GET a\nFLUSHALL", password: nil) == nil)
        precondition(MultiDBQueryCore.buildQueryCommand(config: rdCfg, query: "--eval /etc/passwd", password: nil) == nil)
        precondition(MultiDBQueryCore.buildQueryCommand(config: DBConnectionConfig(engine: .postgres, host: "-bad", port: 5432, database: "db", username: "u"), query: "SELECT 1;", password: nil) == nil)
        precondition(MultiDBQueryCore.buildQueryCommand(config: pgCfg, query: String(repeating: "a", count: 16_385), password: nil) == nil)
        precondition(MultiDBQueryCore.buildQueryCommand(config: pgCfg, query: "SELECT 1;", password: "bad\npass") == nil)

        let tabResult = MultiDBQueryCore.parseTabularOutput("id\tname\n1\tAlice\n2\tBob\n", engine: .postgres)
        precondition(tabResult.columns == ["id", "name"] && tabResult.rowCount == 2 && tabResult.rows[1] == ["2", "Bob"])
        precondition(tabResult.toTSV() == "id\tname\n1\tAlice\n2\tBob")

        // 4. #28 Cloud Deploy Connectors
        precondition(CloudDeployProvider.cloudflarePages.allowedAPIHost == "api.cloudflare.com")
        precondition(CloudDeployProvider.vercel.allowedAPIHost == "api.vercel.com")
        precondition(CloudDeployProvider.railway.allowedAPIHost == "backboard.railway.com")
        precondition(CloudDeployProvider.render.allowedAPIHost == "api.render.com")

        let cfReq = CloudDeployCore.buildListDeploymentsRequest(provider: .cloudflarePages, token: "cf_tok_123", projectID: "my-site", accountID: "acc_123")
        precondition(cfReq != nil && cfReq?.url.host == "api.cloudflare.com" && cfReq?.url.scheme == "https")
        precondition(CloudDeployCore.buildListDeploymentsRequest(provider: .cloudflarePages, token: "cf_tok_123", projectID: "my-site", accountID: nil) == nil)
        precondition(CloudDeployCore.buildListDeploymentsRequest(provider: .vercel, token: "bad\ntok", projectID: "prj_1", accountID: nil) == nil)
        precondition(CloudDeployCore.buildListDeploymentsRequest(provider: .render, token: "rnd_1", projectID: "../etc", accountID: nil) == nil)

        let hookReq = CloudDeployCore.buildTriggerDeployRequest(
            provider: .render,
            token: "rnd_secret",
            projectID: "srv_1",
            accountID: nil,
            deployHookURL: "https://api.render.com/deploy/srv-1?key=abc"
        )
        precondition(hookReq != nil && hookReq?.method == "POST" && hookReq?.headers["Authorization"] == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "http://api.render.com/deploy") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://localhost/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://127.0.0.1/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://192.168.1.10/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://169.254.169.254/latest") == nil)
        // SSRF IPv6 / shorthand / hex / octal rejections + DNS non-false-positive
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://[0:0:0:0:0:ffff:169.254.169.254]/latest") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://127.1/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://169.254.43518/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://0x7f.0.0.1/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://0177.0.0.1/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://127.0.0.0x1/hook") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://169.254.169.0xfe/latest") == nil)
        precondition(CloudDeployCore.buildTriggerDeployRequest(provider: .render, token: "t", projectID: "s", deployHookURL: "https://fd-deploy.example.com/hook") != nil)

        let cfJSON = Data(#"{"result":[{"id":"cf-1","environment":"production","url":"https://my-site.pages.dev","created_on":"2026-05-01T10:00:00Z","latest_stage":{"status":"success"},"deployment_trigger":{"metadata":{"commit_message":"Release v2"}}}]}"#.utf8)
        let cfDeploys = CloudDeployCore.parseDeployments(cfJSON, provider: .cloudflarePages)
        precondition(cfDeploys.count == 1 && cfDeploys[0].status == "success" && cfDeploys[0].commitMessage == "Release v2")

        let vercelJSON = Data(#"{"deployments":[{"uid":"dpl_1","readyState":"READY","target":"production","url":"app-abc.vercel.app","created":1714557600000,"meta":{"githubCommitMessage":"Ship UI"}}]}"#.utf8)
        let vercelDeploys = CloudDeployCore.parseDeployments(vercelJSON, provider: .vercel)
        precondition(vercelDeploys.count == 1 && vercelDeploys[0].previewURL == "https://app-abc.vercel.app" && vercelDeploys[0].createdAtText.hasPrefix("2024-05-01T"))

        let railwayJSON = Data(#"{"data":{"deployments":{"edges":[{"node":{"id":"rw-1","status":"SUCCESS","createdAt":"2026-05-01T08:00:00Z","staticUrl":"api.up.railway.app","meta":{"commitMessage":"Fix worker"}}}]}}}"#.utf8)
        let railwayDeploys = CloudDeployCore.parseDeployments(railwayJSON, provider: .railway)
        precondition(railwayDeploys.count == 1 && railwayDeploys[0].previewURL == "https://api.up.railway.app" && railwayDeploys[0].status == "SUCCESS")

        let renderJSON = Data(#"[{"deploy":{"id":"dep-1","status":"live","trigger":"api","createdAt":"2026-05-01T09:00:00Z","commit":{"message":"Deploy API"}}}]"#.utf8)
        let renderDeploys = CloudDeployCore.parseDeployments(renderJSON, provider: .render)
        precondition(renderDeploys.count == 1 && renderDeploys[0].id == "dep-1" && renderDeploys[0].status == "live")

        // 5. #29 SFTP Dual-Pane & SSH ProxyJump
        let pjGood = SSHProxyJumpConfig(
            alias: "prod-web",
            host: "10.0.1.50",
            port: 2222,
            user: "deploy",
            jumpHost: "bastion.example.com",
            jumpPort: 22,
            jumpUser: "ubuntu",
            identityFile: "~/.ssh/id_ed25519"
        )
        let pjRendered = pjGood.renderSSHConfigBlock()
        precondition(pjRendered != nil)
        precondition(pjRendered?.contains("Host prod-web") == true)
        precondition(pjRendered?.contains("ProxyJump ubuntu@bastion.example.com:22") == true)
        precondition(pjRendered?.contains("IdentityFile ~/.ssh/id_ed25519") == true)

        let pjBadNewline = SSHProxyJumpConfig(alias: "prod\nProxyCommand id", host: "10.0.0.1", user: "u", jumpHost: "b.com", jumpUser: "j")
        precondition(pjBadNewline.renderSSHConfigBlock() == nil)
        let pjBadQuote = SSHProxyJumpConfig(alias: "prod", host: "10.0.0.1", user: "u\"bad", jumpHost: "b.com", jumpUser: "j")
        precondition(pjBadQuote.renderSSHConfigBlock() == nil)
        let pjBadPort = SSHProxyJumpConfig(alias: "prod", host: "10.0.0.1", port: 70000, user: "u", jumpHost: "b.com", jumpUser: "j")
        precondition(pjBadPort.renderSSHConfigBlock() == nil)
        let pjIPv6 = SSHProxyJumpConfig(alias: "prod6", host: "2001:db8::2", port: 22, user: "deploy", jumpHost: "2001:db8::1", jumpPort: 2222, jumpUser: "bastion")
        precondition(pjIPv6.renderSSHConfigBlock()?.contains("ProxyJump bastion@[2001:db8::1]:2222") == true)
        let pjBadDelim = SSHProxyJumpConfig(alias: "prod,evil", host: "10.0.0.1", user: "u@x", jumpHost: "b.com", jumpUser: "j")
        precondition(pjBadDelim.renderSSHConfigBlock() == nil)
        let pjBadDashId = SSHProxyJumpConfig(alias: "prod", host: "10.0.0.1", user: "u", jumpHost: "b.com", jumpUser: "j", identityFile: "-oProxyCommand=id")
        precondition(pjBadDashId.renderSSHConfigBlock() == nil)

        let sftpListCmd = SFTPDualPaneCore.buildListDirectoryCommand(remotePath: "/var/www/app")
        precondition(sftpListCmd != nil && sftpListCmd?.contains("LC_ALL=C") == true && sftpListCmd?.contains("-eq 141") == true)
        precondition(SFTPDualPaneCore.buildListDirectoryCommand(remotePath: "/var/www/../etc") == nil)
        precondition(SFTPDualPaneCore.buildListDirectoryCommand(remotePath: "relative/path") == nil)
        precondition(SFTPDualPaneCore.buildListDirectoryCommand(remotePath: "/var\n/etc") == nil)

        let lsOutput = """
        total 24
        drwxr-xr-x 4 root root 4096 2026-05-01 12:00 .
        drwxr-xr-x 8 root root 4096 2026-05-01 11:00 ..
        drwxr-xr-x 2 root root 4096 2026-05-01 12:05 releases
        -rw-r--r-- 1 root wheel 1024 May  1 12:10 index.html
        lrwxrwxrwx 1 root root 18 2026-05-01 12:15 current -> /var/www/releases/2
        """
        let sftpEntries = SFTPDualPaneCore.parseLsLongOutput(lsOutput)
        precondition(sftpEntries.count == 3)
        precondition(sftpEntries[0].name == "releases" && sftpEntries[0].isDirectory)
        precondition(sftpEntries.contains(where: { $0.name == "index.html" && $0.sizeBytes == 1024 && !$0.isDirectory }))
        precondition(sftpEntries.contains(where: { $0.name == "current" && $0.isSymlink && $0.linkTarget == "/var/www/releases/2" }))

        let perms755 = ChmodPermissions(octal: "0755")
        precondition(perms755 != nil && perms755?.octalString == "0755" && perms755?.symbolicString == "rwxr-xr-x")
        let perms644 = ChmodPermissions(octal: "644")
        precondition(perms644 != nil && perms644?.octalString == "0644" && perms644?.symbolicString == "rw-r--r--")
        precondition(ChmodPermissions(octal: "0888") == nil && ChmodPermissions(octal: "1755") == nil)
        precondition(SFTPDualPaneCore.buildChmodCommand(remotePath: "/var/www/run.sh", octal: "0755")?.contains("chmod 0755 -- '/var/www/run.sh'") == true)
        precondition(SFTPDualPaneCore.buildChmodCommand(remotePath: "/", octal: "0755") == nil)
        precondition(SFTPDualPaneCore.buildChmodCommand(remotePath: "/var/../etc/passwd", octal: "0644") == nil)

        // 6. #30 Net, JWT, Cron & Crypto Utility Belt
        let jwtHeader = NetCryptoUtilityCore.base64URLEncode(#"{"alg":"HS256","typ":"JWT"}"#)
        let jwtPayload = NetCryptoUtilityCore.base64URLEncode(#"{"iss":"3012-ide","sub":"user_42","iat":1700000000,"exp":1700003600}"#)
        let sampleJWT = "\(jwtHeader).\(jwtPayload).sig_demo_123"
        let validJWT = NetCryptoUtilityCore.decodeJWT("Bearer \(sampleJWT)", now: Date(timeIntervalSince1970: 1700000000))
        precondition(validJWT != nil && validJWT?.alg == "HS256" && validJWT?.iss == "3012-ide" && validJWT?.sub == "user_42")
        precondition(validJWT?.isExpired == false && validJWT?.remainingSeconds == 3600)
        let expiredJWT = NetCryptoUtilityCore.decodeJWT(sampleJWT, now: Date(timeIntervalSince1970: 1700003660))
        precondition(expiredJWT != nil && expiredJWT?.isExpired == true && expiredJWT?.remainingSeconds == -60)
        precondition(NetCryptoUtilityCore.decodeJWT("not-a-jwt") == nil)
        precondition(NetCryptoUtilityCore.decodeJWT("a.b") == nil)
        // Numeric `sub` + huge `exp` must never crash Int(Double) or drop claims
        let hugeExpPayload = NetCryptoUtilityCore.base64URLEncode(#"{"sub":42,"exp":1e20}"#)
        let hugeJWT = NetCryptoUtilityCore.decodeJWT("\(jwtHeader).\(hugeExpPayload).sig", now: Date(timeIntervalSince1970: 1700000000))
        precondition(hugeJWT != nil && hugeJWT?.sub == "42" && hugeJWT?.exp != nil && hugeJWT?.remainingSeconds == nil && hugeJWT?.isExpired == false)

        precondition(NetCryptoUtilityCore.explainCron("* * * * *") == "Every minute")
        precondition(NetCryptoUtilityCore.explainCron("*/5 * * * *") == "Every 5 minutes")
        precondition(NetCryptoUtilityCore.explainCron("0 9 * * 1-5")?.contains("09:00") == true)
        precondition(NetCryptoUtilityCore.explainCron("0 9 * * 1-5")?.contains("Monday through Friday") == true)
        precondition(NetCryptoUtilityCore.explainCron("30 2 1 JAN *")?.contains("January") == true)
        precondition(NetCryptoUtilityCore.explainCron("0 0 * * 7")?.contains("Sunday") == true)
        precondition(NetCryptoUtilityCore.explainCron("60 * * * *") == nil)
        precondition(NetCryptoUtilityCore.explainCron("0 24 * * *") == nil)
        precondition(NetCryptoUtilityCore.explainCron("0 0 0 * *") == nil)
        precondition(NetCryptoUtilityCore.explainCron("0 0 * 13 *") == nil)
        precondition(NetCryptoUtilityCore.explainCron("0 0 * * 8") == nil)
        precondition(NetCryptoUtilityCore.explainCron("*/0 * * * *") == nil)
        precondition(NetCryptoUtilityCore.explainCron("10-5 * * * *") == nil)
        precondition(NetCryptoUtilityCore.explainCron("* * * *") == nil)

        precondition(NetCryptoUtilityCore.base64Decode(NetCryptoUtilityCore.base64Encode("3012 IDE 🚀")) == "3012 IDE 🚀")
        precondition(NetCryptoUtilityCore.base64URLDecode(NetCryptoUtilityCore.base64URLEncode("a+b/c=d?")) == "a+b/c=d?")
        precondition(NetCryptoUtilityCore.urlPercentDecode(NetCryptoUtilityCore.urlPercentEncode("a b&c=1/2")) == "a b&c=1/2")
        precondition(NetCryptoUtilityCore.hexEncode("ABC") == "414243")
        precondition(NetCryptoUtilityCore.hexDecode("414243") == "ABC")
        precondition(NetCryptoUtilityCore.hexDecode("414") == nil && NetCryptoUtilityCore.hexDecode("ZZ") == nil)

        // NIST RFC 6234 SHA-256 test vectors (empty, 3-byte, 56-byte multi-block, 112-byte 2-block)
        precondition(
            NetCryptoUtilityCore.sha256Hex("")
                == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        precondition(
            NetCryptoUtilityCore.sha256Hex("abc")
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        precondition(
            NetCryptoUtilityCore.sha256Hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
                == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
        precondition(
            NetCryptoUtilityCore.sha256Hex("abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmnhijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu")
                == "cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1"
        )

        let uuid1 = NetCryptoUtilityCore.generateUUIDv4()
        let uuid2 = NetCryptoUtilityCore.generateUUIDv4()
        precondition(uuid1.count == 36 && uuid1 != uuid2 && uuid1 == uuid1.lowercased())
        precondition(NetCryptoUtilityCore.isValidTCPProbeHost("1.1.1.1") && NetCryptoUtilityCore.isValidTCPProbeHost("api.example.com"))
        precondition(!NetCryptoUtilityCore.isValidTCPProbeHost("-bad") && !NetCryptoUtilityCore.isValidTCPProbeHost("a b"))
        precondition(NetCryptoUtilityCore.isValidPort(443) && !NetCryptoUtilityCore.isValidPort(0) && !NetCryptoUtilityCore.isValidPort(65536))
    }
}
