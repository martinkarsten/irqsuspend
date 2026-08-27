MEMCACHED=~/work/memcached/memcached
MUTILATE=./mutilate
MEMKEYS=1000000
PERFALT=/usr/local/perf/bin/perf
FGDIR=~/work/FlameGraph
NDCLI="linux/net-next/tools/net/ynl/pyynl/cli.py --no-schema --output-json --spec linux/net-next/Documentation/netlink/specs/netdev.yaml"
TRACING=true
COALESCEd="na na na na na na na na na na na na"
COALESCEx="na na na na na na na na na na na na"
SERVER=$1
unset WATTSUP
case $SERVER in
	red01|red01vm) # mlx4
		COALESCEd=" on  na 16  44 na na 16  16 na 256 na  na" # default
		COALESCEx="off  na  0   1 na na 16  16 na 256 na  na" # RX coalescing off
		;;
	atlas109|tilly01|tilly01vm|tilly02|node10) # mlx5
		COALESCEd=" on  on  8 128 na na  8 128 na na  on off" # default
		COALESCEx="off  on  0   1 na na  8 128 na na  on off" # RX coalescing off
		;;
	husky10) # ice
		COALESCEd=" on  on 50  na na na 50  na na na  na  na" # default
		COALESCEx="off  on  0  na na na 50  na na na  na  na" # RX coalescing off
		;;
esac
case $SERVER in
	atlas109)
		IFACE=ens3np0; SERVER_IP=192.168.199.119; DRIVER=atlas110; CLIENTS=atlas111,atlas112
		BASECORE=0; MAXCORES=8; OTHER="8-15"; HTBASE=16; MUTCORES=16; QPS="300000 600000 900000"
		QPS1="40000 80000 120000"
		mem_events=",mem_inst_retired.all_loads,mem_inst_retired.all_stores"
		power_events=",energy-pkg,energy-ram"
		;;
	red01)
		IFACE=enp130s0; SERVER_IP=10.10.0.1; DRIVER=red02; CLIENTS=red03,red04,red05,red06,red08,red09
		BASECORE=0; MAXCORES=4; OTHER="6-11"; HTBASE=12; MUTCORES=12; QPS="100000 150000 200000 250000"
		;;
	red01vm)
		IFACE=enp7s0; SERVER_IP=10.10.0.1; DRIVER=red02; CLIENTS=red03,red04,red05,red06,red08,red09
		BASECORE=0; MAXCORES=4; OTHER="5-6"; HTBASE=0; MUTCORES=12; QPS="100000 150000 200000"
		;;
	tilly01)
		IFACE=ens2f0np0; SERVER_IP=192.168.199.1; DRIVER=tilly02; CLIENTS=tilly03,tilly04,tilly05,tilly06,tilly07,tilly08
		BASECORE=0; MAXCORES=8; OTHER="8-15"; HTBASE=16; MUTCORES=16; QPS="200000 400000 600000"
		QPS1="25000 50000 75000"
		mem_events=",mem_uops_retired.all_loads,mem_uops_retired.all_stores"
		power_events=",energy-cores"
		;;
	tilly01vm)
		IFACE=enp7s0; SERVER_IP=192.168.199.9; DRIVER=tilly02; CLIENTS=tilly03,tilly04,tilly05,tilly06,tilly07,tilly08
		BASECORE=0; MAXCORES=8; OTHER="8-15"; HTBASE=0; MUTCORES=16; QPS="200000 400000 600000"
		;;
	tilly02)
		IFACE=ens2np0; SERVER_IP=192.168.199.2; DRIVER=tilly01; CLIENTS=tilly03,tilly04,tilly05,tilly06,tilly07,tilly08
		BASECORE=0; MAXCORES=8; OTHER="8-15"; HTBASE=16; MUTCORES=16; QPS="200000 400000 600000"
		mem_events=",mem_uops_retired.all_loads,mem_uops_retired.all_stores"
		power_events=",energy-cores"
		;;
	node10)
		IFACE=ens1np0; SERVER_IP=192.168.126.110; DRIVER=node01; CLIENTS=node03,node04,node05,node06,node07,node08
		BASECORE=0; MAXCORES=8; OTHER="8-9"; HTBASE=10; MUTCORES=10; QPS="200000 400000 600000 800000 1000000"
		;;
	husky10)
		IFACE=enp2s0f0np0; SERVER_IP=192.168.195.30; DRIVER=husky00; CLIENTS=husky02,husky04,husky06,husky07,husky09
		BASECORE=0; MAXCORES=8; OTHER="8-15"; HTBASE=0; MUTCORES=16; QPS="200000 400000 600000"
		QPS1="20000 40000 60000"
		mem_events=",mem_uops_retired.all_loads,mem_uops_retired.all_stores"
		power_events=",energy-pkg,energy-ram"
		WATTSUP="sudo ~/watts-up/wattsup /dev/ttyUSB0 watts"
		;;
	*)
		echo unknown server $SERVER; exit 1;;
esac
