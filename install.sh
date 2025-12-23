#!/bin/bash

# ====================================================
# Shadowsocks (Rust) 自动追新版 (v5.0)
# 特点：智能BBR识别、自动获取GitHub最新版、全路径调用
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

# 检查 Root 权限
[[ $EUID -ne 0 ]] && echo -e "${RED}错误：请使用 root 权限运行此脚本！${PLAIN}" && exit 1

# 检查 BBR 状态函数
check_bbr_status() {
    local status=$(/sbin/sysctl net.ipv4.tcp_congestion_control | awk '{print $3}')
    if [ "$status" == "bbr" ]; then
        return 0 # 已开启
    else
        return 1 # 未开启
    fi
}

# 自动获取 GitHub 最新版本号
get_latest_version() {
    echo -e "${CYAN}正在检测 GitHub 最新版本...${PLAIN}"
    LATEST_VER=$(curl -s https://api.github.com/repos/shadowsocks/shadowsocks-rust/releases/latest | jq -r .tag_name)
    
    if [[ -z "$LATEST_VER" || "$LATEST_VER" == "null" ]]; then
        echo -e "${YELLOW}警告：无法连接 GitHub API，将使用默认稳定版 v1.24.0${PLAIN}"
        SS_VERSION="v1.24.0"
    else
        SS_VERSION=$LATEST_VER
        echo -e "${GREEN}检测到最新版本：${SS_VERSION}${PLAIN}"
    fi
}

# 安装必要依赖
install_deps() {
    echo -e "${CYAN}正在初始化基础依赖...${PLAIN}"
    apt update && apt install -y wget xz-utils jq openssl curl qrencode
}

# 展示配置汇总面板
show_info_panel() {
    if [[ -f "$CONF_FILE" ]]; then
        local port=$(jq -r .server_port $CONF_FILE)
        local key=$(jq -r .password $CONF_FILE)
        local method=$(jq -r .method $CONF_FILE)
        local ip=$(curl -s ipv4.icanhazip.com)
        [[ -z "$ip" ]] && ip="你的服务器IP"
        
        local userinfo=$(echo -n "${method}:${key}" | base64 -w 0)
        local ss_link="ss://${userinfo}@${ip}:${port}#SS_$(hostname)"

        echo -e "\n${GREEN}================================================${PLAIN}"
        echo -e "${GREEN}        Shadowsocks (Rust) 连接信息${PLAIN}"
        echo -e "${GREEN}================================================${PLAIN}"
        echo -e "${CYAN} IP 地址    :${PLAIN}  ${ip}"
        echo -e "${CYAN} 端口      :${PLAIN}  ${YELLOW}${port}${PLAIN}"
        echo -e "${CYAN} 密码      :${PLAIN}  ${YELLOW}${key}${PLAIN}"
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

# 2. 开启 BBR 加速
enable_bbr() {
    echo -e "${CYAN}正在配置 BBR...${PLAIN}"
    if ! grep -q "net.core.default_qdisc=fq" /etc/sysctl.conf; then
        echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
        echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
        /sbin/sysctl -p
    else
        /sbin/sysctl -p
    fi
    
    if check_bbr_status; then
        echo -e "${GREEN}状态确认：BBR 已成功运行！${PLAIN}"
    else
        echo -e "${RED}状态确认：BBR 启动失败。${PLAIN}"
    fi
}

# 1. 安装/更新函数
do_install() {
    install_deps
    get_latest_version
    
    echo -e "\n${CYAN}--- 开始配置参数 ---${PLAIN}"
    echo -en "${YELLOW}请输入服务端口 [10000-65535] (默认随机): ${PLAIN}"
    read USER_PORT
    [[ -z "$USER_PORT" ]] && USER_PORT=$(shuf -i 10000-60000 -n 1)

    echo -e "\n${CYAN}请选择加密方式:${PLAIN}"
    echo -e " ${GREEN}1)${PLAIN} 2022-blake3-aes-128-gcm"
    echo -e " ${GREEN}2)${PLAIN} 2022-blake3-aes-256-gcm ${YELLOW}(推荐)${PLAIN}"
    echo -en "${YELLOW}请选择 [1-2, 默认2]: ${PLAIN}"
    read METHOD_CHOICE
    if [[ "$METHOD_CHOICE" == "1" ]]; then
        METHOD="2022-blake3-aes-128-gcm"; KEY_LEN=16
    else
        METHOD="2022-blake3-aes-256-gcm"; KEY_LEN=32
    fi

    echo -en "\n${YELLOW}请输入自定义密码 (留空随机生成): ${PLAIN}"
    read USER_PWD
    if [[ -z "$USER_PWD" ]]; then
        FINAL_KEY=$(openssl rand -base64 $KEY_LEN)
    else
        FINAL_KEY=$(echo -n "$USER_PWD" | openssl dgst -binary -sha256 | openssl base64)
        [[ "$KEY_LEN" == "16" ]] && FINAL_KEY=${FINAL_KEY:0:22}
    fi

    echo -e "\n${CYAN}--- 正在下载安装 ---${PLAIN}"
    URL="https://github.com/shadowsocks/shadowsocks-rust/releases/download/$SS_VERSION/shadowsocks-$SS_VERSION.x86_64-unknown-linux-gnu.tar.xz"
    wget -qO ss.tar.xz $URL
    tar -xvf ss.tar.xz -C /usr/local/bin/
    rm ss.tar.xz

    mkdir -p $CONF_DIR
    cat <<EOF > $CONF_FILE
{
    "server": "0.0.0.0",
    "server_port": $USER_PORT,
    "password": "$FINAL_KEY",
    "method": "$METHOD",
    "timeout": 300,
    "fast_open": false
}
EOF

    cat <<EOF > $SERVICE_FILE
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
    systemctl enable shadowsocks-rust
    systemctl restart shadowsocks-rust

    echo -e "\n${GREEN}安装成功！${PLAIN}"
    
    # --- 智能 BBR 提示 ---
    if check_bbr_status; then
        echo -e "${GREEN}检测到系统已开启 BBR 加速，跳过配置。${PLAIN}"
    else
        echo -e "${YELLOW}建议：检测到当前未开启 BBR 加速，开启后可显著提升网速。${PLAIN}"
        read -p "是否立即开启 BBR？(y/n, 默认y): " bbr_confirm
        [[ -z "$bbr_confirm" ]] && bbr_confirm="y"
        if [[ "$bbr_confirm" == "y" || "$bbr_confirm" == "Y" ]]; then
            enable_bbr
        fi
    fi

    show_info_panel
}

# 菜单入口
clear
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -e "${CYAN}           Shadowsocks (Rust) 管理菜单${PLAIN}"
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -e " ${GREEN}1.${PLAIN} 安装 / 自动更新至最新版"
echo -e " ${GREEN}2.${PLAIN} 开启 BBR 网络加速"
echo -e " ${GREEN}3.${PLAIN} 查看分享链接与二维码"
echo -e " ${GREEN}4.${PLAIN} 重启服务"
echo -e " ${GREEN}5.${PLAIN} 彻底卸载"
echo -e " ${GREEN}0.${PLAIN} 退出"
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -en "${YELLOW}请输入数字 [0-5]: ${PLAIN}"
read choice

case $choice in
    1) do_install ;;
    2) enable_bbr ;;
    3) show_info_panel ;;
    4) systemctl restart shadowsocks-rust && echo -e "${GREEN}服务已重启${PLAIN}" ;;
    5) 
        systemctl stop shadowsocks-rust
        systemctl disable shadowsocks-rust
        rm -f $SERVICE_FILE
        rm -rf $CONF_DIR
        rm -f $BIN_PATH
        echo -e "${GREEN}卸载完成。${PLAIN}"
        ;;
    *) exit 0 ;;
esac
