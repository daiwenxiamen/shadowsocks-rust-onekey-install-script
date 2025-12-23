# How to use
Only test on Debian 11+ 

Download the script
<pre>
wget –no-check-certificate -O install.sh https://raw.githubusercontent.com/daiwenxiamen/shadowsocks-rust-onekey-install-script/refs/heads/main/install.sh
</pre>

Grant execute permissions to the file
<pre>
chmod +x install.sh
</pre>

Run file
<pre>
./install.sh 2>&1 | tee install.log
</pre>
