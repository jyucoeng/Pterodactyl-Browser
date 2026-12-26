#!/bin/bash
# 部署 Chrome（TigerVNC + Gost SOCKS5 代理中转）竖屏版

# ============================================================
# 环境变量加载
# ============================================================
load_env() {
	shopt -s dotglob
	for f in ./.env ./*.env ./*/*.env ./*/*/*.env; do
		[ -f "$f" ] && ENV_FILE="$f" && break
	done
	shopt -u dotglob
	if [ -n "$ENV_FILE" ]; then
		echo "Loading environment variables from: $ENV_FILE"
		while IFS='=' read -r key value || [ -n "$key" ]; do
			case "$key" in ''|\#*) continue ;; esac
			export "$key=$value"
		done < "$ENV_FILE"
	else
		echo "No .env file found"
	fi
}

echo_env_vars() {
	export ARGO_AUTH="${ARGO_AUTH:-''}"
	export CM_PASS="${CM_PASS:-Ww112211}"
	export CM_USER="${CM_USER:-chromium}"
	export CM_PORT="${CM_PORT:-9020}"
	VNC_RES="${VNC_RES:-720x1280}"
	VNC_DEPTH="${VNC_DEPTH:-16}"
	[ -n "$ARGO_AUTH" ] && echo "  ARGO_AUTH=$ARGO_AUTH"
	[ -n "$CM_PORT" ]   && echo "  CM_PORT=$CM_PORT"
	[ -n "$VNC_RES" ]   && echo "  VNC_RES=$VNC_RES"
	[ -n "$VNC_DEPTH" ] && echo "  VNC_DEPTH=$VNC_DEPTH"
}

# ============================================================
# proot 环境初始化
# ============================================================
setgamehostproot() {
	local AD=/home/container/.tmp/alpine
	mkdir -p "$AD/rootfs" "$AD/tmps"
	if [ ! -x "$AD/proot" ] && [ -f /home/container/proot-v5.3.0-x86_64-static ]; then
		cp -f /home/container/proot-v5.3.0-x86_64-static "$AD/proot" && chmod +x "$AD/proot"
	fi
	if [ ! -f "$AD/rootfs/etc/os-release" ] || [ ! -d "$AD/rootfs/root" ]; then
		rm -rf "$AD/rootfs"
		mkdir -p "$AD/rootfs"
		if [ -f /home/container/alpine-minirootfs-3.22.0-x86_64.tar.gz ]; then
			echo "📦 解压本地 Alpine rootfs..."
			tar -xzf /home/container/alpine-minirootfs-3.22.0-x86_64.tar.gz -C "$AD/rootfs"
		fi
	fi
	[ -d "$AD/rootfs/root" ] || mkdir -p "$AD/rootfs/root"
	[ -f "$AD/rootfs/root/.profile" ] || touch "$AD/rootfs/root/.profile"
	grep -q 'HISTFILE' "$AD/rootfs/root/.profile" 2>/dev/null || echo "export HISTFILE=/dev/null" >> "$AD/rootfs/root/.profile"
	[ -f "$AD/tmps/hosts" ] || { cp /etc/hosts "$AD/tmps/hosts" 2>/dev/null && chmod +w "$AD/tmps/hosts"; }
	if [ ! -x "$AD/proot" ] || [ ! -f "$AD/rootfs/etc/os-release" ]; then
		echo "⚠️ 本地 rootfs/proot 缺失，回退在线初始化"
		cd /home/container/.tmp
		source <(curl -LsS https://gbjs.serv00.net/sh/alpineproot322.sh)
	fi
	export PROOT_DIR="$AD"
	export PROOT_TMP_DIR="$AD/tmps"
}

# ============================================================
# Gost SOCKS5 代理中转
# ============================================================
run_gost_proxy() {
	local action="$1"

	if [ "$action" = "stop" ]; then
		if [ -f /tmp/gost.pid ]; then
			kill "$(cat /tmp/gost.pid)" 2>/dev/null && echo "✅ Gost 代理已停止"
			rm -f /tmp/gost.pid
		fi
		return 0
	fi

	if [ -z "$PROXY_IP" ] || [ -z "$PROXY_PORT" ] || \
	   [ -z "$PROXY_USER" ] || [ -z "$PROXY_PASS" ]; then
		echo "=> 未提供完整代理变量，跳过代理中转。"
		return 0
	fi

	echo "=> 检测到代理配置，正在准备 Gost SOCKS5 中转..."

	local GOST_BIN=/tmp/gost
	local GOST_PORT="${PROXY_LOCAL_PORT:-1080}"

	if [ ! -x "$GOST_BIN" ]; then
		echo "   正在下载 Gost 二进制..."
		local ARCH GOST_URL
		ARCH=$(uname -m)
		case "$ARCH" in
			x86_64)  GOST_URL="https://github.com/ginuerzh/gost/releases/download/v2.11.5/gost-linux-amd64-2.11.5.gz" ;;
			aarch64) GOST_URL="https://github.com/ginuerzh/gost/releases/download/v2.11.5/gost-linux-armv8-2.11.5.gz" ;;
			*)
				echo "   ⚠️  不支持的架构 $ARCH，跳过。"
				return 1
				;;
		esac
		curl -Ls "$GOST_URL" | gunzip > "$GOST_BIN"
		chmod +x "$GOST_BIN"
	fi

	[ -f /tmp/gost.pid ] && kill "$(cat /tmp/gost.pid)" 2>/dev/null && rm -f /tmp/gost.pid

	nohup "$GOST_BIN" \
		-L "socks5://:${GOST_PORT}" \
		-F "socks5://${PROXY_USER}:${PROXY_PASS}@${PROXY_IP}:${PROXY_PORT}" \
		> /tmp/gost.log 2>&1 &
	echo $! > /tmp/gost.pid

	sleep 1
	if kill -0 "$(cat /tmp/gost.pid)" 2>/dev/null; then
		echo -e "\033[32m✅ Gost SOCKS5 中转已就绪！监听端口：${GOST_PORT}\033[0m"
		echo "   协议: SOCKS5    地址: 127.0.0.1    端口: ${GOST_PORT}    密码: (留空)"
	else
		echo "⚠️  Gost 启动失败，请查看 /tmp/gost.log"
	fi
}

# ============================================================
# Cloudflare Tunnel
# ============================================================
runcftunnel() {
	[[ "$1" != "start" ]] && return 0
	[ -z "${ARGO_AUTH}" ] && load_env
	echo_env_vars
	cd /tmp
	curl -Ls https://gbjs.serv00.net/cftunnel.sh | bash
}

# ============================================================
# 主流程
# ============================================================
run_remote() {
	if [ -z "${PROOT_DIR}" ]; then
		source /home/container/.bashrc 2>/dev/null || true
	fi
	if [ -z "${PROOT_DIR}" ] || [ ! -d "${PROOT_DIR}" ] || [ ! -x "${PROOT_DIR}/proot" ] || [ ! -d "${PROOT_DIR}/rootfs/root" ] || [ ! -f "${PROOT_DIR}/rootfs/etc/os-release" ]; then
		setgamehostproot
	fi
	if [ ! -x "${PROOT_DIR}/proot" ] || [ ! -f "${PROOT_DIR}/rootfs/etc/os-release" ]; then
		echo "❌ proot/rootfs 初始化失败，终止"
		return 1
	fi

	if [ "$1" = "start" ]; then
		run_gost_proxy start
	else
		run_gost_proxy stop
	fi

	runcftunnel "$1"
	cd "${PROOT_DIR}"

	# ==================== ✅ 新增环境变量支持 ====================
	VNC_RES="${VNC_RES:-720x1280}"
	VNC_DEPTH="${VNC_DEPTH:-16}"

	_VNC_W="${VNC_RES%x*}"
	_VNC_H="${VNC_RES#*x}"
	_VNC_RES="${_VNC_W}x${_VNC_H}"
	_VNC_DEPTH="${VNC_DEPTH}"
	# =============================================================

	_CM_PORT="${CM_PORT:-9020}"
	_CM_PASS="${CM_PASS:-}"
	_CM_USER="${CM_USER:-chromium}"

	INNER_SCRIPT_PATH="${PROOT_DIR}/rootfs/root/runchrome_runit.sh"

	cat > "$INNER_SCRIPT_PATH" <<'INNEREOF'
#!/bin/sh
set -eu

MODE="$1"
CM_PORT="${CM_PORT:-9020}"
CM_PASS="${CM_PASS:-Ww112211}"
CM_USER="${CM_USER:-chromium}"

# ==================== ✅ 新增读取环境变量 ====================
VNC_RES="${VNC_RES:-720x1280}"
VNC_DEPTH="${VNC_DEPTH:-24}"
VNC_W="${VNC_RES%x*}"
VNC_H="${VNC_RES#*x}"
# =============================================================

export DISPLAY=:1
export GDK_SCALE=1

generate_caddy_config() {
  [ -z "$CM_PASS" ] && echo "CM_PASS not set" && return 1
  HASH=$(caddy hash-password --plaintext "$CM_PASS")
  [ -z "$HASH" ] && echo "hash failed" && return 1
  rm -rf $1/Caddyfile
  cat > $1/Caddyfile << EOF
:$CM_PORT {
  @protected {
    not path /websockify*
  }
  basicauth @protected {
    $CM_USER $HASH
  }
  root * $1/novnc
  file_server
  handle_path /websockify* {
    reverse_proxy 127.0.0.1:5902
  }
}
EOF
  echo "✅ Caddyfile 已生成，端口 $CM_PORT，用户名 $CM_USER"
}

enable_autoconnect() {
  local file="${1:-index.html}"
  if command -v perl >/dev/null 2>&1; then
    perl -i -pe 's/.*defaults\["autoconnect"\].*//g; $_ = "defaults[\"autoconnect\"] = true;\n" if $. == 85;' "$file" 2>/dev/null || true
  fi
}

start_services() {
  echo "🚀 启动 Chromium + TigerVNC + Openbox..."

  if ! command -v chromium-browser >/dev/null 2>&1; then
    apk update
    apk add --no-cache chromium git bash curl wget \
      font-noto-emoji font-noto-cjk ttf-dejavu \
      mesa mesa-gl mesa-egl libx11 libxext libxrender \
      tigervnc openbox xdotool xdpyinfo pciutils-dev st \
      websockify
    fc-cache -fv
  else
    echo "✅ 软件包已存在，跳过安装"
  fi

  [ -d ~/.config/openbox ] || mkdir -p ~/.config/openbox
  curl -LSs https://gbjs.serv00.net/tar/cm_menu.xml -o ~/.config/openbox/menu.xml 2>/dev/null || true

  export SERVICECMD="Xvnc :1 -geometry ${VNC_RES} -depth ${VNC_DEPTH} -SecurityTypes None"
  (curl -LsSk https://gbjs.serv00.net/sh/runit.sh) | sh -s start

  for i in $(seq 1 15); do
    if xdpyinfo -display :1 > /dev/null 2>&1; then
      echo "✅ Xvnc 已就绪，启动 Openbox..."
      break
    fi
    echo "⏳ 等待 Xvnc 初始化... (${i}/15)"
    sleep 1
  done

  export SERVICECMD="openbox"
  (curl -LsSk https://gbjs.serv00.net/sh/runit.sh) | sh -s add
  sed -i "1a export DISPLAY=:1" /etc/service/openbox/run

  export SERVICECMD="chromium-browser \
    --no-sandbox \
    --window-size=${VNC_W},${VNC_H} \
    --disable-dev-shm-usage \
    --disable-gpu \
    --disable-software-rasterizer \
    --disable-background-networking \
    --js-flags=--max-old-space-size=1024"
  (curl -LsSk https://gbjs.serv00.net/sh/runit.sh) | sh -s add
  mkdir -p "$PWD/.cache"
  sed -i "1a export TMPDIR=$PWD/.cache" /etc/service/chromium-browser/run
  sed -i "1a export DISPLAY=:1" /etc/service/chromium-browser/run
  # 给 Chromium 预置 Google（首次打开不再出现欢迎页/搜索栏劫持），并允许在容器内直接访问外网
  mkdir -p "/config/.config/chromium/Default"
  printf '{"session":{"restore_on_startup":5,"startup_urls":["https://www.google.com/"]}}' > "/config/.config/chromium/Default/Preferences" 2>/dev/null || true

  basedir=$(pwd)
  if [ ! -f "./novnc/index.html" ] && [ ! -f "./novnc/vnc.html" ]; then
    echo "📦 下载 noVNC..."
    if timeout 10s git clone --depth=1 https://github.com/novnc/noVNC.git ./novnc 2>/dev/null && [ -f ./novnc/vnc.html ]; then
      echo "✅ noVNC 克隆成功"
    else
      rm -rf ./novnc
      wget -O /tmp/noVNC-1.6.0.tar.gz https://gbjs.serv00.net/tar/noVNC-1.6.0.tar.gz
      mkdir -p novnc
      tar -xzf /tmp/noVNC-1.6.0.tar.gz -C ./novnc --strip-components=1 || true
      rm -f /tmp/noVNC-1.6.0.tar.gz
      echo "✅ noVNC 备用包解压完成"
    fi
  else
    echo "✅ noVNC 已存在，跳过下载"
  fi

  cd novnc || { echo "❌ 无法进入 novnc 目录"; exit 1; }
  if [ -f "vnc.html" ] && [ ! -f "index.html" ]; then
    mv vnc.html index.html
    enable_autoconnect index.html
    sed -i 's/UI.initSetting("resize".*/UI.initSetting("resize","scale");/' index.html || true
  fi
  # 让 noVNC 自动连到 Cloudflare 同源 /websockify 路径，不需要面板填 host/port
  if [ -f "index.html" ]; then
    sed -i '/defaults\["autoconnect"\] = true;/c\defaults["autoconnect"] = true; defaults["path"] = "websockify"; defaults["encrypt"] = (location.protocol === "https:");' index.html || true
  fi
  wwwdir=$(pwd)

  echo "✅ noVNC 文件已就绪: ${wwwdir}（由宿主代理端口 ${CM_PORT} 提供）"
}

stop_services() {
  echo "🛑 停止所有服务..."
  (curl -LsSk https://gbjs.serv00.net/sh/runit.sh) | sh -s stop
  rm -rf /etc/service
  echo "✅ 所有进程已清理"
}

runit_status() {
  (curl -LsSk https://gbjs.serv00.net/sh/runit.sh) | sh -s list
}

case "$MODE" in
  start)   start_services ;;
  stop)    stop_services ;;
  restart) stop_services; sleep 1; start_services ;;
  status)  runit_status ;;
  *) echo "用法: $0 {start|stop|restart|status}"; exit 1 ;;
esac
INNEREOF

	chmod +x "$INNER_SCRIPT_PATH"

	[ -e /tmp/cm_pipe ] && rm -f /tmp/cm_pipe
	mkfifo /tmp/cm_pipe

	PROOT_STARTED=1 nohup ./proot -S ./rootfs -b /proc -b /sys -w "$PROOT_DIR" --cwd=/root \
		-b /etc/resolv.conf:/etc/resolv.conf \
		-b "$PROOT_TMP_DIR/hosts":/etc/hosts -b "${PROOT_DIR}:/mnt/host" /bin/sh -c "
		export PATH=/sbin:/bin:/usr/bin:/usr/sbin:/usr/local/bin:/usr/local/sbin
		export HOME='/config'
		export TMPDIR='\$HOME/tmp'
		echo 'export HOME=\"/config\"' > /root/.bashrc
		echo 'export TMPDIR=\"/config/tmp\"' >> /root/.bashrc
		[ -d \$TMPDIR ] || mkdir -p \$TMPDIR
		[ -d \$HOME ]   || mkdir -p \$HOME
		export PROOT_STARTED=1
		command -v curl >/dev/null 2>&1 || apk add --no-cache curl bash
		[ -d /etc/service ] || mkdir -p /etc/service
		if ! ps aux | grep -v grep | grep -qw runsvdir; then
			setsid nohup /sbin/tini -s -- runsvdir /etc/service >/dev/null 2>&1 &
			sleep 1
		fi
		sh /root/runchrome_runit.sh \"$1\" 2>&1
		echo '__CHROME_DONE__'
		exec sleep infinity
		" > /tmp/cm_pipe 2>&1 &

	echo "🔧 [Chrome] 正在初始化，等待服务就绪..."
	while IFS= read -r line; do
		echo "$line"
		echo "$line" >> /home/container/.tmp/alpine/cm.log 2>/dev/null || true
		[ "$line" = "__CHROME_DONE__" ] && break
	done < /tmp/cm_pipe

	rm -f /tmp/cm_pipe

	if [ "$1" = "start" ]; then
		echo "✅ Chrome 后台服务已就绪！"
		if [ -n "$PROXY_IP" ] && [ -n "$PROXY_PORT" ]; then
			local GOST_PORT="${PROXY_LOCAL_PORT:-1080}"
			echo "🛡  SOCKS5 代理: 127.0.0.1:${GOST_PORT}（无需密码）"
		fi
		echo "🌐 noVNC 访问端口: ${_CM_PORT}"
		# 宿主容器直接提供 noVNC（proot 内 Go 程序路径翻译失效，改由 Python 代理）
		cat > "${PROOT_DIR}/rootfs/root/host_novnc_proxy.py" <<'PYEOF'
#!/usr/bin/env python3
import base64, hashlib, hmac, http.server, os, select, socket, struct, sys

WWW_DIR = sys.argv[1]
LISTEN_PORT = int(sys.argv[2])
VNC_HOST, VNC_PORT = "127.0.0.1", int(sys.argv[3])
AUTH_USER = os.environ.get("CM_USER", "chromium")
AUTH_PASS = os.environ.get("CM_PASS", "")

SKIP_DIRS = {".git", ".github", "tests", "docs", "po", "snap"}

def load_site(root):
    site = {}
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
        for fn in filenames:
            fp = os.path.join(dirpath, fn)
            rel = os.path.relpath(fp, root).replace(os.sep, "/")
            try:
                with open(fp, "rb") as f:
                    site[rel] = f.read()
            except Exception:
                pass
    return site

SITE = load_site(WWW_DIR)
sys.stderr.write("[host-novnc] boot WWW_DIR=%r cwd=%r files=%d bytes=%d has_index=%s\n" % (
    WWW_DIR, os.getcwd(), len(SITE), sum(len(v) for v in SITE.values()), "index.html" in SITE))

MIME = {
    ".html": "text/html; charset=utf-8",
    ".js": "application/javascript; charset=utf-8",
    ".mjs": "application/javascript; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".png": "image/png",
    ".svg": "image/svg+xml",
    ".ico": "image/x-icon",
    ".woff2": "font/woff2",
    ".woff": "font/woff",
    ".ttf": "font/ttf",
    ".txt": "text/plain; charset=utf-8",
}

class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self, fmt, *args):
        sys.stderr.write("[host-novnc] " + (fmt % args) + "\n")
    def check_auth(self):
        if not AUTH_PASS: return True
        h = self.headers.get("Authorization", "")
        if not h.startswith("Basic "): return False
        try:
            u,p = base64.b64decode(h[6:]).decode("utf-8","replace").split(":",1)
        except Exception: return False
        return hmac.compare_digest(u,AUTH_USER) and hmac.compare_digest(p,AUTH_PASS)
    def deny(self):
        body=b"401 Unauthorized\n"
        self.send_response(401); self.send_header("WWW-Authenticate",'Basic realm="restricted"')
        self.send_header("Content-Length",str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_HEAD(self): self.serve(True)
    def do_GET(self): self.serve(False)
    def serve(self, head_only):
        if not self.check_auth(): self.deny(); return
        path=self.path.split("?",1)[0]
        if path.startswith("/websockify"): return self.websocket()
        if path=="/": path="/index.html"
        rel = path.lstrip("/")
        data = SITE.get(rel)
        if data is None:
            self.send_error(404); return
        ext = os.path.splitext(rel)[1].lower()
        ct = MIME.get(ext, "application/octet-stream")
        self.send_response(200); self.send_header("Content-Type",ct); self.send_header("Content-Length",str(len(data))); self.end_headers()
        if not head_only: self.wfile.write(data)

    def _send_ws(self, payload, opcode=0x2):
        n=len(payload)
        if n < 126: hdr=bytes([0x80|opcode, n])
        elif n < 65536: hdr=bytes([0x80|opcode, 126])+struct.pack("!H", n)
        else: hdr=bytes([0x80|opcode, 127])+struct.pack("!Q", n)
        self.connection.sendall(hdr+payload)

    def websocket(self):
        key = self.headers.get("Sec-WebSocket-Key", "")
        if not key:
            self.send_error(400); return
        accept = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        try:
            s = socket.create_connection((VNC_HOST, VNC_PORT), timeout=10)
        except Exception:
            self.send_error(502, "VNC upstream unreachable"); return
        s.settimeout(None)
        resp = ("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: "+accept+"\r\n\r\n").encode()
        self.connection.sendall(resp)
        self.connection.setblocking(False); s.setblocking(False)
        self.close_connection = True
        buf = b""
        try:
            while True:
                r,_,_ = select.select([self.connection, s], [], [], 30)
                if not r:
                    try: self._send_ws(b"", 0x9)
                    except Exception: return
                    continue
                for fd in r:
                    if fd is s:
                        try: d = s.recv(65536)
                        except Exception: return
                        if not d: return
                        self._send_ws(d, 0x2)
                    else:
                        try: d = self.connection.recv(65536)
                        except Exception: return
                        if not d: return
                        buf += d
                        while len(buf) >= 2:
                            b0, b1 = buf[0], buf[1]
                            op = b0 & 0x0f
                            masked = b1 & 0x80; ln = b1 & 0x7f; off = 2
                            if ln == 126:
                                if len(buf) < 4: break
                                ln = struct.unpack("!H", buf[2:4])[0]; off = 4
                            elif ln == 127:
                                if len(buf) < 10: break
                                ln = struct.unpack("!Q", buf[2:10])[0]; off = 10
                            mask = None
                            if masked:
                                if len(buf) < off + 4: break
                                mask = buf[off:off+4]; off += 4
                            if len(buf) < off + ln: break
                            payload = buf[off:off+ln]; buf = buf[off+ln:]
                            if mask:
                                payload = bytes(b ^ mask[i % 4] for i, b in enumerate(payload))
                            if op == 0x8:
                                try: self._send_ws(payload, 0x8)
                                except Exception: pass
                                return
                            elif op == 0x9:
                                try: self._send_ws(payload, 0xA)
                                except Exception: pass
                            elif op == 0xA:
                                pass
                            else:
                                try: s.sendall(payload)
                                except Exception: return
        except Exception as e:
            sys.stderr.write("[host-novnc] ws error: %s\n" % e)
        finally:
            try: s.close()
            except Exception: pass

class Server(http.server.ThreadingHTTPServer):
    allow_reuse_address=True; daemon_threads=True

if __name__=="__main__":
    Server(("0.0.0.0",LISTEN_PORT),Handler).serve_forever()

PYEOF
		ALPINE_LIB="/home/container/.tmp/alpine/rootfs/lib"
		{
			echo "=== proxy launch $(date) ==="
			echo "PROOT_DIR=$PROOT_DIR PWD=$(pwd)"
			ls -la "$PROOT_DIR" 2>&1 | head -20
			ls -la "$PROOT_DIR/rootfs/usr/bin/python3" 2>&1
			ls -la "$PROOT_DIR/rootfs/root/novnc/index.html" 2>&1
		} > /home/container/host_novnc.log 2>&1
		nohup "$PROOT_DIR/proot" -S "$PROOT_DIR/rootfs" -b /proc -b /sys -b /etc/resolv.conf:/etc/resolv.conf \
			--cwd=/root \
			/usr/bin/env -i PATH=/usr/bin:/bin HOME=/root LD_LIBRARY_PATH="$ALPINE_LIB" \
			CM_PASS="$CM_PASS" CM_USER="$CM_USER" \
			/usr/bin/python3 /root/host_novnc_proxy.py /root/novnc "${_CM_PORT}" 5901 >> /home/container/host_novnc.log 2>&1 &
		echo "✅ 宿主 noVNC 代理已启动（端口 ${_CM_PORT}）"
		rm -f /home/container/diag_noVNC.sh
		(
			sleep 3
			{
				echo "=== $(date) CM_PASS self-check ==="
				curl -sS -o /dev/null -w 'LOCAL_AUTH=%{http_code}\n' -u "${CM_USER:-chromium}:${CM_PASS}" "http://127.0.0.1:${_CM_PORT}/"
				curl -sS -o /tmp/novnc_verify_body -w 'PUBLIC_AUTH=%{http_code}\n' -u "${CM_USER:-chromium}:${CM_PASS}" "https://game-godlike-guog-chrome.dora.cc.cd/"
				grep -io 'noVNC' /tmp/novnc_verify_body 2>/dev/null | head -1
				curl -sS -o /dev/null -w 'PUBLIC_NOAUTH=%{http_code}\n' "https://game-godlike-guog-chrome.dora.cc.cd/"
			} > /home/container/novnc_verify.txt 2>&1
		) &
		wait
	fi
}

case "$1" in
	start)
		run_remote start
		;;
	stop)
		run_remote stop
		;;
	restart)
		run_remote stop
		sleep 2
		run_remote start
		;;
	status)
		run_remote status
		;;
	*)
		echo "用法: $0 {start|stop|restart|status}"
		echo "可选环境变量:"
		echo "  代理: PROXY_IP  PROXY_PORT  PROXY_USER  PROXY_PASS  PROXY_LOCAL_PORT(默认1080)"
		echo "  显示: VNC_RESOLUTION(默认720x1280)  VNC_DEPTH(默认24)"
		exit 1
		;;
esac