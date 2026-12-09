#!/bin/bash

# ====================================================
# Shadowsocks (Rust) 自动追新版 (v5.1)
# 特点：适配 Debian/Ubuntu (x86_64)、安全隔离下载、平滑升级、独立 sysctl 配置
# ====================================================

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
PLAIN='\033[0m'

# 常量定义
CONF_DIR="/etc/shadowsocks-rust"
CONF_FILE="$CONF_DIR/config.json"
BIN_PATH="/usr/local/bin/ssserver"
SERVICE_FILE="/etc/systemd/system/shadowsocks-rust.service"
SYSCTL_BBR_FILE="/etc/sysctl.d/99-bbr.conf"

# 检查 Root 权限
[[ $EUID -ne 0 ]] && echo -e "${RED}错误：请使用 root 权限运行此脚本！${PLAIN}" && exit 1

# 检查 BBR 状态函数
check_bbr_status() {
    local status
    status=$(/sbin/sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
    [[ "$status" == "bbr" ]]
}

# 自动获取 GitHub 最新版本号
get_latest_version() {
    echo -e "${CYAN}正在检测 GitHub 最新版本...${PLAIN}"
    LATEST_VER=$(curl -s --max-time 10 https://api.github.com/repos/shadowsocks/shadowsocks-rust/releases/latest | jq -r .tag_name)
    if [[ -z "$LATEST_VER" || "$LATEST_VER" == "null" ]]; then
        echo -e "${YELLOW}警告：无法连接 GitHub API，将使用默认稳定版 v1.24.0${PLAIN}"
        SS_VERSION="v1.24.0"
    else
        SS_VERSION="$LATEST_VER"
        echo -e "${GREEN}检测到最新版本：${SS_VERSION}${PLAIN}"
    fi
}

# 安装必要依赖
install_deps() {
    echo -e "${CYAN}正在初始化基础依赖...${PLAIN}"
    apt-get update && apt-get install -y wget xz-utils jq openssl curl qrencode
}

# 展示配置汇总面板
show_info_panel() {
    if [[ -f "$CONF_FILE" ]]; then
        local port key method ip userinfo ss_link
        port=$(jq -r .server_port "$CONF_FILE")
        key=$(jq -r .password "$CONF_FILE")
        method=$(jq -r .method "$CONF_FILE")
        ip=$(curl -s --max-time 5 ipv4.icanhazip.com)
        [[ -z "$ip" ]] && ip="你的服务器IP"

        userinfo=$(echo -n "${method}:${key}" | base64 -w 0)
        ss_link="ss://${userinfo}@${ip}:${port}#SS_$(hostname)"

        echo -e "\n${GREEN}================================================${PLAIN}"
        echo -e "${GREEN}        Shadowsocks (Rust) 连接信息${PLAIN}"
        echo -e "${GREEN}================================================${PLAIN}"
        echo -e "${CYAN} IP 地址    :${PLAIN}  ${ip}"
        echo -e "${CYAN} 端口       :${PLAIN}  ${YELLOW}${port}${PLAIN}"
        echo -e "${CYAN} 密码       :${PLAIN}  ${YELLOW}${key}${PLAIN}"
        echo -e "${CYAN} 加密方式   :${PLAIN}  ${YELLOW}${method}${PLAIN}"
        echo -e "${GREEN}------------------------------------------------${PLAIN}"
        echo -e "${CYAN} 分享链接   :${PLAIN}"
        echo -e " ${ss_link}"
        echo -e "${GREEN}------------------------------------------------${PLAIN}"
        echo -e "${CYAN} 手机扫码导入:${PLAIN}"
        qrencode -t ansiutf8 "$ss_link"
        echo -e "${GREEN}================================================${PLAIN}"
    else
        echo -e "${RED}错误：未找到配置文件！${PLAIN}"
    fi
}

# 2. 开启 BBR 加速 (写入独立配置文件，适配 Debian 13)
enable_bbr() {
    echo -e "${CYAN}正在配置 BBR...${PLAIN}"
    mkdir -p /etc/sysctl.d
    cat <<EOF > "$SYSCTL_BBR_FILE"
net.core.default_qdisc=fq
net.ipv4.tcp_congestion_control=bbr
EOF
    /sbin/sysctl --system >/dev/null 2>&1

    if check_bbr_status; then
        echo -e "${GREEN}状态确认：BBR 已成功运行！${PLAIN}"
    else
        echo -e "${RED}状态确认：BBR 启动失败，请检查当前内核是否支持 tcp_bbr。${PLAIN}"
    fi
}

# 1. 安装/更新函数
do_install() {
    install_deps
    get_latest_version

    local KEEP_CONFIG="n"
    if [[ -f "$CONF_FILE" ]]; then
        echo -e "\n${YELLOW}检测到已有配置文件 ($CONF_FILE)${PLAIN}"
        read -rp "是否保留现有端口与密码仅升级内核？(Y/n, 默认Y): " keep_confirm
        [[ -z "$keep_confirm" || "$keep_confirm" == "y" || "$keep_confirm" == "Y" ]] && KEEP_CONFIG="y"
    fi

    if [[ "$KEEP_CONFIG" == "n" ]]; then
        echo -e "\n${CYAN}--- 开始配置参数 ---${PLAIN}"
        while true; do
            echo -en "${YELLOW}请输入服务端口 [10000-65535] (默认随机): ${PLAIN}"
            read -r USER_PORT
            if [[ -z "$USER_PORT" ]]; then
                USER_PORT=$(shuf -i 10000-60000 -n 1)
                break
            elif [[ "$USER_PORT" =~ ^[0-9]+$ ]] && (( USER_PORT >= 10000 && USER_PORT <= 65535 )); then
                break
            else
                echo -e "${RED}输入无效，请输入 10000 到 65535 之间的数字！${PLAIN}"
            fi
        done

        echo -e "\n${CYAN}请选择加密方式:${PLAIN}"
        echo -e "  ${GREEN}1)${PLAIN} 2022-blake3-aes-128-gcm"
        echo -e "  ${GREEN}2)${PLAIN} 2022-blake3-aes-256-gcm ${YELLOW}(推荐)${PLAIN}"
        echo -en "${YELLOW}请选择 [1-2, 默认2]: ${PLAIN}"
        read -r METHOD_CHOICE
        if [[ "$METHOD_CHOICE" == "1" ]]; then
            METHOD="2022-blake3-aes-128-gcm"
            KEY_LEN=16
        else
            METHOD="2022-blake3-aes-256-gcm"
            KEY_LEN=32
        fi

        echo -en "\n${YELLOW}请输入自定义密码 (留空随机生成): ${PLAIN}"
        read -r USER_PWD
        if [[ -z "$USER_PWD" ]]; then
            FINAL_KEY=$(openssl rand -base64 "$KEY_LEN")
        else
            if [[ "$KEY_LEN" == "16" ]]; then
                FINAL_KEY=$(echo -n "$USER_PWD" | openssl dgst -binary -sha256 | head -c 16 | openssl base64)
            else
                FINAL_KEY=$(echo -n "$USER_PWD" | openssl dgst -binary -sha256 | openssl base64)
            fi
        fi
    fi

    echo -e "\n${CYAN}--- 正在下载安装 ---${PLAIN}"
    local TMP_DIR
    TMP_DIR=$(mktemp -d)
    trap 'rm -rf "$TMP_DIR"' RETURN

    local URL="https://github.com/shadowsocks/shadowsocks-rust/releases/download/${SS_VERSION}/shadowsocks-${SS_VERSION}.x86_64-unknown-linux-gnu.tar.xz"
    if ! wget --timeout=20 -qO "$TMP_DIR/ss.tar.xz" "$URL"; then
        echo -e "${RED}错误：下载失败，请检查网络连接或版本号 (${SS_VERSION})，现有环境未被修改。${PLAIN}"
        return 1
    fi

    if ! tar -xf "$TMP_DIR/ss.tar.xz" -C "$TMP_DIR" ssserver; then
        echo -e "${RED}错误：解压失败，压缩包可能已损坏，现有环境未被修改。${PLAIN}"
        return 1
    fi

    install -m 755 "$TMP_DIR/ssserver" "$BIN_PATH"

    if [[ "$KEEP_CONFIG" == "n" ]]; then
        mkdir -p "$CONF_DIR"
        cat <<EOF > "$CONF_FILE"
{
    "server": "0.0.0.0",
    "server_port": $USER_PORT,
    "password": "$FINAL_KEY",
    "method": "$METHOD",
    "timeout": 300,
    "fast_open": false
}
EOF
    fi

    cat <<EOF > "$SERVICE_FILE"
[Unit]
Description=Shadowsocks-rust Service
After=network.target

[Service]
Type=simple
User=root
ExecStart=$BIN_PATH -c $CONF_FILE
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable shadowsocks-rust >/dev/null 2>&1
    systemctl restart shadowsocks-rust

    if systemctl is-active --quiet shadowsocks-rust; then
        echo -e "\n${GREEN}安装/更新成功！当前版本：$($BIN_PATH --version)${PLAIN}"
    else
        echo -e "\n${RED}警告：服务启动异常，请运行 journalctl -u shadowsocks-rust -n 20 查看日志。${PLAIN}"
        return 1
    fi

    # --- 智能 BBR 提示 (默认不开启) ---
    if check_bbr_status; then
        echo -e "${GREEN}检测到系统已开启 BBR 加速，跳过配置。${PLAIN}"
    else
        echo -e "${YELLOW}提示：检测到当前未开启 BBR 加速。${PLAIN}"
        read -rp "是否立即开启 BBR？(y/N, 默认n): " bbr_confirm
        if [[ "$bbr_confirm" == "y" || "$bbr_confirm" == "Y" ]]; then
            enable_bbr
        fi
    fi

    show_info_panel
}

# 菜单入口
clear
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -e "${CYAN}         Shadowsocks (Rust) 管理菜单 v5.1${PLAIN}"
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -e "  ${GREEN}1.${PLAIN} 安装 / 自动更新至最新版"
echo -e "  ${GREEN}2.${PLAIN} 开启 BBR 网络加速"
echo -e "  ${GREEN}3.${PLAIN} 查看分享链接与二维码"
echo -e "  ${GREEN}4.${PLAIN} 重启服务"
echo -e "  ${GREEN}5.${PLAIN} 彻底卸载"
echo -e "  ${GREEN}0.${PLAIN} 退出"
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -en "${YELLOW}请输入数字 [0-5]: ${PLAIN}"
read -r choice

case $choice in
    1) do_install ;;
    2) enable_bbr ;;
    3) show_info_panel ;;
    4) systemctl restart shadowsocks-rust && echo -e "${GREEN}服务已重启${PLAIN}" ;;
    5)
        systemctl stop shadowsocks-rust 2>/dev/null
        systemctl disable shadowsocks-rust 2>/dev/null
        rm -f "$SERVICE_FILE"
        rm -rf "$CONF_DIR"
        rm -f "$BIN_PATH"
        rm -f "$SYSCTL_BBR_FILE"
        /sbin/sysctl --system >/dev/null 2>&1
        echo -e "${GREEN}卸载完成（已清理服务、配置、主程序及 BBR 配置）。${PLAIN}"
        ;;
    *) exit 0 ;;
esac
