#!/bin/sh
exec ssh -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new \
  -o "ProxyCommand=ssh -W %h:%p -o BatchMode=yes -o ConnectTimeout=8 -o StrictHostKeyChecking=accept-new kirosbr@cachyos-ia.netbird.grevire" \
  kirosbr@cachyos-ia.netbird.grevire "$@"
