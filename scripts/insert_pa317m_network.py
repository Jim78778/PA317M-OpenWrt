#!/usr/bin/env python3
# 在 02_network 的 edgecore,eap111 分组后插入 jcg,pa317m（LAN/WAN 分组）。
# 由 setup_tree_2410.sh 调用；独立成 .py 避免 shell heredoc 缩进/转义问题。
p = 'target/linux/mediatek/filogic/base-files/etc/board.d/02_network'
s = open(p).read()
if 'jcg,pa317m' not in s:
    old = '\tedgecore,eap111|\\\n'
    assert old in s, 'anchor edgecore,eap111 not found in 02_network'
    s = s.replace(old, old + '\tjcg,pa317m|\\\n', 1)
    open(p, 'w').write(s)
    print('02_network: jcg,pa317m added to lan/wan group')
else:
    print('02_network: jcg,pa317m already present')
