# -*- mode: ruby -*-
# vi: set ft=ruby :
#
# devops-infra: 本地 DevOps 自动化平台 Vagrant 定义
# 8 台虚拟机（gitlab-ce / n8n / dev|test|prod x linux|win）
# 网络：单网卡 -> DevOps-Switch（内部交换机，静态 192.168.77.x，
#       默认路由 via 192.168.77.1 走宿主 NetNat 上外网）
# 管理通道：vagrant 在 VM 无 IPv4 时自动用 IPv6 link-local 连接（Hyper-V provider 特性），
#           静态 IP 配置完成后切换到 192.168.77.x
# 迁移：
#   原 Hyper-V 方案 -> 现 VirtualBox 方案（2026-09-02 切换）
#   - 生产 VM（gitlab-ce / n8n）：VBoxManage 直接管理，接 DevOpsNet natnetwork（192.168.77.0/24）
#   - 环境机（dev/test/prod x linux|win）：Vagrant 拉起，virtualbox provider 把 nic1 接 DevOpsNet
#   联网：scripts/create-virtualbox-net.ps1 建 DevOpsNet natnetwork 后 vagrant up 即可

require 'yaml'

base_dir = File.expand_path(__dir__)
cfg = YAML.load_file(File.join(base_dir, 'config', 'machines.yml'))
machines = cfg['machines']

Vagrant.configure('2') do |config|
  machines.each do |m|
    config.vm.define m['name'] do |node|
      node.vm.box = m['box']
      node.vm.box_version = m['box_version'] if m['box_version']
      node.vm.hostname = m['hostname']

      if m['os'] == 'windows'
        node.vm.guest = :windows
        node.vm.communicator = 'winrm'
        node.winrm.username = 'vagrant'
        node.winrm.password = 'vagrant'
        node.winrm.transport = 'plaintext'
        node.winrm.basic_auth_only = true
      end

      node.vm.provider 'hyperv' do |hv|
        hv.vmname = m['name']
        hv.cpus = m['cpus']
        hv.memory = m['memory']
        hv.maxmemory = m['memory']
        hv.enable_virtualization_extensions = true
      end

      # VirtualBox provider（转换后的生产 VM 用 VBoxManage 直接管理；此 provider 用于从盒子新建环境机）
      # 用法：vagrant up <env> --provider virtualbox
      node.vm.provider 'virtualbox' do |vb|
        vb.memory = m['memory']
        vb.cpus = m['cpus']
        vb.gui = false
        # 唯一网卡 nic1 接 DevOpsNet natnetwork（192.168.77.0/24，网关 .1 自带 NAT）
        # 静态 IP 由 provisioning/common-*.sh 在首块网卡上动态探测配置
        vb.customize ['modifyvm', :id, '--nic1', 'natnetwork']
        vb.customize ['modifyvm', :id, '--natnetwork1', 'DevOpsNet']
      end

      # 网络：Hyper-V 走 DevOps-Switch；VirtualBox 把 nic1 接 DevOpsNet（不在此声明 network，避免 Vagrant 另建 host-only 适配器抢 .1）
      if ENV['VAGRANT_PROVIDER'] == 'virtualbox'
        node.ssh.host = m['ip']
      else
        bridge_name = (ENV['VAGRANT_PROVIDER'] == 'vmware_desktop') ? 'VMnet1' : cfg['switch']
        node.vm.network 'public_network', bridge: bridge_name, auto_config: false
      end

      # Hyper-V 同步文件夹不可靠，统一禁用（配置走 git/脚本分发）
      node.vm.synced_folder '.', '/vagrant', disabled: true

      common_env = {
        'MACHINE_IP'   => m['ip'],
        'MACHINE_NAME' => m['hostname'],
        'GATEWAY'      => cfg['gateway'],
        'DNS1'         => cfg['dns'][0],
        'DNS2'         => cfg['dns'][1],
        'GITLAB_RUNNER_TOKEN' => ENV['GITLAB_RUNNER_TOKEN'].to_s
      }

      if m['os'] == 'windows'
        node.vm.provision 'shell',
          path: File.join(base_dir, 'provisioning', 'env-win.ps1'),
          env: common_env
      elsif m['os'] == 'freebsd'
        # FreeBSD：基础网络配置 + 各机器脚本（shell 默认 /bin/sh，脚本内自行处理 bash）
        node.vm.provision 'shell',
          path: File.join(base_dir, 'provisioning', 'common-freebsd.sh'),
          env: common_env
        Array(m['scripts']).each do |s|
          node.vm.provision 'shell',
            path: File.join(base_dir, 'provisioning', s),
            env: common_env
        end
      else
        node.vm.provision 'shell',
          path: File.join(base_dir, 'provisioning', 'common-linux.sh'),
          env: common_env
        Array(m['scripts']).each do |s|
          node.vm.provision 'shell',
            path: File.join(base_dir, 'provisioning', s),
            env: common_env
        end
      end
    end
  end
end
