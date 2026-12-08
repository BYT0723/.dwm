#!/bin/bash

# system notify
# $1 level [low | normal | critical]
# $2 title
# $3 information
# 结果/错误/警告进 dunst history (用户可能错过, 需要回看);
# low 是瞬时状态 (下载中/已复制/已切换), 不进 history, 避免污染未读计数。
system-notify() {
    local cat=()
    [[ "$1" == "low" ]] && cat=(-c history-ignore)
    notify-send "${cat[@]}" -u "$1" " $2" "\n$3"
}

# 即时反馈 (normal 级但不值得回看): 如 "No downloads yet" / 校验失败提示
# $1 level [low | normal | critical]
# $2 title
# $3 information
info-notify() {
    notify-send -c history-ignore -u "$1" " $2" "\n$3"
}

tool-notify() {
    notify-send -c tools -u "$1" " $2" "\n$3"
}
