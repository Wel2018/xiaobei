#!/bin/bash
[ -f "$HOME/.bashrc" ] && source "$HOME/.bashrc"

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONFIG_FILE="$ROOT_DIR/boot_items.yaml"
PARSE_SCRIPT="$ROOT_DIR/parse_config.py"
TEMP_FILE="/tmp/xiaobei_launch_list.txt"
PID_FILE="/tmp/xiaobei_run_pids.txt"
TERMINAL_TYPE=""
SERVICE_PORTS="${SERVICE_PORTS:-8000 5173 8001 8006 8554}"

# ==================== 端口检测与关闭 ====================

port_in_use() {
    local port="$1"
    if command -v ss > /dev/null 2>&1; then
        ss -H -ltn "sport = :$port" 2> /dev/null | grep -q .
    elif command -v netstat > /dev/null 2>&1; then
        netstat -ltn 2> /dev/null | awk -v p=":$port" '$4 ~ p"$" {found=1} END{exit !found}'
    else
        (echo > "/dev/tcp/127.0.0.1/$port") > /dev/null 2>&1
    fi
}

pids_on_port() {
    local port="$1"
    local pids=""
    if command -v lsof > /dev/null 2>&1; then
        pids="$(lsof -tiTCP:"$port" -sTCP:LISTEN 2> /dev/null || true)"
    elif command -v fuser > /dev/null 2>&1; then
        pids="$(fuser -n tcp "$port" 2> /dev/null || true)"
    elif command -v ss > /dev/null 2>&1; then
        pids="$(ss -H -ltnp "sport = :$port" 2> /dev/null | grep -oE 'pid=[0-9]+' | cut -d= -f2 | sort -u | tr '\n' ' ' || true)"
    fi
    echo "$pids"
}

kill_pids() {
    local pids="$1"
    [ -z "$pids" ] && return 0

    local pid
    for pid in $pids; do
        [ "$pid" = "$$" ] && continue
        kill -TERM "$pid" 2> /dev/null || true
    done
    sleep 2
    for pid in $pids; do
        [ "$pid" = "$$" ] && continue
        if kill -0 "$pid" 2> /dev/null; then
            kill -KILL "$pid" 2> /dev/null || true
        fi
    done
}

do_close() {
    echo "========================================"
    echo "执行关闭流程"
    echo "========================================"

    local all_pids=""
    local port pids

    for port in $SERVICE_PORTS; do
        pids="$(pids_on_port "$port")"
        if [ -n "$pids" ]; then
            echo "[INFO] 端口 $port 上的进程: $pids"
            all_pids="$all_pids $pids"
        fi
    done

    if [ -f "$PID_FILE" ]; then
        pids="$(tr '\n' ' ' < "$PID_FILE")"
        if [ -n "$pids" ]; then
            echo "[INFO] 后台启动记录中的进程: $pids"
            all_pids="$all_pids $pids"
        fi
        rm -f "$PID_FILE"
    fi

    # 清理本仓库子项目遗留进程（不影响其他路径下的同名进程）
    pkill -f "$ROOT_DIR/xiaobei-" 2> /dev/null || true

    kill_pids "$all_pids"
    echo "关闭完成。"
}

# ==================== 启动流程 ====================

detect_terminal() {
    if command -v gnome-terminal &> /dev/null; then
        TERMINAL_TYPE="gnome-terminal"
    elif command -v xfce4-terminal &> /dev/null; then
        TERMINAL_TYPE="xfce4-terminal"
    elif command -v konsole &> /dev/null; then
        TERMINAL_TYPE="konsole"
    elif command -v xterm &> /dev/null; then
        TERMINAL_TYPE="xterm"
    else
        TERMINAL_TYPE="none"
    fi
}

try_launch() {
    local title="$1"
    local workdir="$2"
    local script="$3"
    local wait_time="${4:-1}"
    local cmd="cd \"$workdir\" && bash \"$script\"; exec bash"

    echo "启动: $title (等待 ${wait_time}s)"

    case "$TERMINAL_TYPE" in
        gnome-terminal)
            gnome-terminal --title="$title" -- bash -lc "$cmd"
            ;;
        xfce4-terminal)
            xfce4-terminal --title="$title" --hold --command="bash -lc '$cmd'"
            ;;
        konsole)
            konsole --hold -p tabtitle="$title" -e bash -lc "$cmd"
            ;;
        xterm)
            xterm -T "$title" -hold -e bash -lc "$cmd"
            ;;
        *)
            echo "[WARN] 未检测到图形终端，改为在后台运行: $title"
            (cd "$workdir" && bash "$script") &
            echo $! >> "$PID_FILE"
            ;;
    esac

    sleep "$wait_time"
}

check_run_script() {
    local path="$1"
    if [ ! -f "$path" ]; then
        echo "[ERROR] 找不到 $path"
        return 1
    fi
    if [ ! -x "$path" ]; then
        chmod +x "$path"
    fi
    return 0
}

do_run() {
    if ! command -v python3 &> /dev/null; then
        echo "[ERROR] 需要 python3 来解析 YAML 配置"
        exit 1
    fi
    if [ ! -f "$CONFIG_FILE" ]; then
        echo "[ERROR] 配置文件不存在: $CONFIG_FILE"
        exit 1
    fi
    if [ ! -f "$PARSE_SCRIPT" ]; then
        echo "[ERROR] 解析脚本不存在: $PARSE_SCRIPT"
        exit 1
    fi

    cd "$ROOT_DIR"
    detect_terminal
    : > "$PID_FILE"

    printf "========================================\n"
    printf "一键启动 xiaobei\n"
    printf "========================================\n"
    printf "使用终端：%s\n" "$TERMINAL_TYPE"
    printf "配置文件：%s\n" "$CONFIG_FILE"
    printf "========================================\n\n"

    python3 "$PARSE_SCRIPT" "$CONFIG_FILE" "$TEMP_FILE"
    if [ ! -f "$TEMP_FILE" ]; then
        echo "[ERROR] 未能生成启动列表"
        exit 1
    fi

    while IFS='|' read -r module script wait_time status; do
        [ -z "$module" ] && continue

        if [ "$status" = "skip" ] || [ "$script" = "__skip__" ]; then
            echo "[INFO] 跳过: $module"
            continue
        fi

        script_ext=".sh"
        script_path="$ROOT_DIR/$module/$script$script_ext"

        if ! check_run_script "$script_path"; then
            echo "[WARNING] 脚本不存在，跳过: $script_path"
            continue
        fi

        # xiaobei-wait 作为启动闸门：同步等待网络就绪后再启动后续服务
        if [ "$module" = "xiaobei-wait" ]; then
            echo "[INFO] 同步等待网络就绪: $script_path"
            bash "$script_path"
            continue
        fi

        try_launch "$module - $script" "$ROOT_DIR/$module" "$script$script_ext" "$wait_time"
    done < "$TEMP_FILE"

    rm -f "$TEMP_FILE"

    printf "\n========================================\n"
    printf "启动完成。\n"
    if [ "$TERMINAL_TYPE" = "none" ]; then
        printf "当前系统未检测到可用图形终端，脚本已在后台启动。\n"
    else
        printf "请查看新打开的终端窗口。\n"
    fi
    printf "========================================\n"
}

# ==================== 入口 ====================

MODE="${1:-auto}"
case "$MODE" in
    run)
        do_run
        ;;
    close)
        do_close
        ;;
    auto)
        running_ports=""
        for port in $SERVICE_PORTS; do
            if port_in_use "$port"; then
                running_ports="$running_ports $port"
            fi
        done

        if [ -n "$running_ports" ]; then
            echo "[INFO] 检测到运行中的服务端口:${running_ports}"
            echo "[INFO] 存在已运行服务，执行关闭流程（包括部分运行的情况）"
            do_close
        else
            echo "[INFO] 未检测到运行中的服务端口，执行启动流程"
            do_run
        fi
        ;;
    *)
        echo "用法: $0 [auto|run|close]"
        exit 1
        ;;
esac
