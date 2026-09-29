# 把 GitLab root 口令设为「主备共用」口令（主对齐备，不改备机）。
# 口令来源：默认 /root/.gitlab-rootpass（600，主机唯一事实源，绝不入仓库）；
#           可用环境变量 ROOT_PW_FILE 指定（用于以 git 用户运行、/root 不可读时）。
# 用法:
#   doas -u git sh -c 'cd /usr/local/www/gitlab && \
#     ROOT_PW_FILE=/usr/local/www/gitlab/tmp/.gm-rootpw RAILS_ENV=production \
#     bundle exec rails runner tmp/set-root-password.rb'

u = User.find_by_username('root')
abort('ERR: root user not found') unless u

pw_file = ENV['ROOT_PW_FILE'] || '/root/.gitlab-rootpass'
abort("ERR: password file not readable: #{pw_file}") unless File.readable?(pw_file)

pw = File.read(pw_file).strip
abort('ERR: empty password file') if pw.empty?

u.password = pw
u.password_confirmation = pw
u.password_automatically_set = false
u.skip_reconfirmation! if u.respond_to?(:skip_reconfirmation!)

if u.save
  puts "OK root password set (len=#{pw.length})"
else
  abort('ERR save failed: ' + u.errors.full_messages.join('; '))
end
