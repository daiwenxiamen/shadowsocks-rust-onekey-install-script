#!/bin/bash

# ====================================================
# Shadowsocks (Rust) 终极美化版 (v3.5)
# 修复：全路径调用、色彩增强、实时二维码、参数汇总
# ====================================================

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
CYAN='\033[0;36m'
PLAIN='\033[0m'

# 常量
CONF_DIR="/etc/shadowsocks-rust"
CONF_FILE="$CONF_DIR/config.json"
BIN_PATH="/usr/local/bin/ssserver"
SERVICE_FILE="/etc/systemd/system/shadowsocks-rust.service"
SS_VERSION="v1.18.0"

# 检查 Root
[[ $EUID -ne 0 ]] && echo -e "${RED}错误：请使用 root 权限运行此脚本！${PLAIN}" && exit 1

# 安装必要工具 (基础包 + 二维码包)
install_deps() {
    echo -e "${CYAN}正在初始化基础依赖 (wget, jq, openssl, qrencode)...${PLAIN}"
    apt update && apt install -y wget xz-utils jq openssl curl qrencode
}

# 生成分享信息面板 (含二维码)
show_info_panel() {
    if [[ -f "$CONF_FILE" ]]; then
        local port=$(jq -r .server_port $CONF_FILE)
        local key=$(jq -r .password $CONF_FILE)
        local method=$(jq -r .method $CONF_FILE)
        local ip=$(curl -s ipv4.icanhazip.com)
        [[ -z "$ip" ]] && ip="你的服务器IP"
        
        # 构建分享链接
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
        echo -e "${CYAN} 手机扫码导入 (请确保终端背景为黑色):${PLAIN}"
        qrencode -t ansiutf8 "$ss_link"
        echo -e "${GREEN}================================================${PLAIN}"
    else
        echo -e "${RED}错误：未找到配置文件，请先执行安装！${PLAIN}"
    fi
}

# 1. 安装函数
do_install() {
    install_deps
    
    echo -e "\n${CYAN}--- 开始配置参数 ---${PLAIN}"
    # 端口配置
    echo -en "${YELLOW}请输入服务端口 [10000-65535] (默认随机): ${PLAIN}"
    read USER_PORT
    [[ -z "$USER_PORT" ]] && USER_PORT=$(shuf -i 10000-60000 -n 1)

    # 加密配置
    echo -e "\n${CYAN}请选择加密方式:${PLAIN}"
    echo -e " ${GREEN}1)${PLAIN} 2022-blake3-aes-128-gcm"
    echo -e " ${GREEN}2)${PLAIN} 2022-blake3-aes-256-gcm ${YELLOW}(默认推荐)${PLAIN}"
    echo -en "${YELLOW}请选择 [1-2, 默认2]: ${PLAIN}"
    read METHOD_CHOICE
    if [[ "$METHOD_CHOICE" == "1" ]]; then
        METHOD="2022-blake3-aes-128-gcm"
        KEY_LEN=16
    else
        METHOD="2022-blake3-aes-256-gcm"
        KEY_LEN=32
    fi

    # 密码配置
    echo -en "\n${YELLOW}请输入自定义密码 (留空则自动生成): ${PLAIN}"
    read USER_PWD
    if [[ -z "$USER_PWD" ]]; then
        FINAL_KEY=$(openssl rand -base64 $KEY_LEN)
    else
        # 将用户密码哈希化以符合 SS-2022 规范
        FINAL_KEY=$(echo -n "$USER_PWD" | openssl dgst -binary -sha256 | openssl base64)
        [[ "$KEY_LEN" == "16" ]] && FINAL_KEY=${FINAL_KEY:0:22}
    fi

    echo -e "\n${CYAN}--- 正在安装程序 (x86_64) ---${PLAIN}"
    URL="https://github.com/shadowsocks/shadowsocks-rust/releases/download/$SS_VERSION/shadowsocks-$SS_VERSION.x86_64-unknown-linux-gnu.tar.xz"
    wget -qO ss.tar.xz $URL
    tar -xvf ss.tar.xz -C /usr/local/bin/
    rm ss.tar.xz

    # 写入配置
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

    # 写入服务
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

    echo -e "\n${GREEN}安装成功并已启动！${PLAIN}"
    show_info_panel
}

# 2. 开启 BBR
enable_bbr() {
    echo -e "${CYAN}正在配置 BBR...${PLAIN}"
    if ! grep -q "net.core.default_qdisc=fq" /etc/sysctl.conf; then
        echo "net.core.default_qdisc=fq" >> /etc/sysctl.conf
        echo "net.ipv4.tcp_congestion_control=bbr" >> /etc/sysctl.conf
        /sbin/sysctl -p
    else
        /sbin/sysctl -p
    fi
    
    local status=$(/sbin/sysctl net.ipv4.tcp_congestion_control | awk '{print $3}')
    if [ "$status" == "bbr" ]; then
        echo -e "${GREEN}状态确认：BBR 已成功运行！${PLAIN}"
    else
        echo -e "${RED}状态确认：BBR 启动失败，请检查系统内核是否支持。${PLAIN}"
    fi
}

# 菜单入口
clear
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -e "${CYAN}           Shadowsocks (Rust) 管理菜单${PLAIN}"
echo -e "${CYAN}------------------------------------------------${PLAIN}"
echo -e " ${GREEN}1.${PLAIN} 安装 / 重新安装"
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
        echo -e "${GREEN}卸载已完成。${PLAIN}"
        ;;
    *) exit 0 ;;
esac
