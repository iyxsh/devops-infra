#!/usr/bin/env ruby
# fix-gitlab-job-token-key.rb - 生成并设置 GitLab CI job token 签名密钥
# 用法: 放到 /usr/local/www/gitlab/ 下, 以 git 用户执行:
#   su -l git -c "cd /usr/local/www/gitlab && bin/rails runner -e production fix-gitlab-job-token-key.rb"
# 背景: GitLab setup 若未生成该密钥, 所有 runner 请求(Rack::Attack 解码 JWT)会 500:
#   RuntimeError: CI job token signing key is not set
# 验证: 设置后 PATCH /api/v4/jobs/:id/trace 应返回 202/416 而非 500
begin
  settings = Gitlab::CurrentSettings.current_application_settings
  if settings.ci_job_token_signing_key.present?
    puts "ALREADY_SET"
  else
    key = OpenSSL::PKey::RSA.generate(2048)
    settings.ci_job_token_signing_key = key.to_pem
    settings.save!
    puts "KEY_GENERATED_AND_SAVED"
  end
  s2 = Gitlab::CurrentSettings.current_application_settings
  puts "VERIFY key_set=#{s2.ci_job_token_signing_key.present?} len=#{s2.ci_job_token_signing_key.to_s.length}"
rescue => e
  puts "ERR #{e.class}: #{e.message}"
  puts e.backtrace.first(8).join("\n")
end
