# 首位创作者 · 美国 USD 人工对账

1. 在 App Store Connect「付款和财务报告」下载已结算月份的 **All Countries or Regions (Detailed)**，解压后保存在受限财务目录。保留原始文件、SHA-256 和行号。不要把真实订单、报表或密钥提交到仓库。
2. 从已验证的生产交易中选取已绑定创作者码的 original，以 purchased、id 排序，定位第一笔非试用且金额大于零的交易。遇到第一笔已退款，整条跳过；续费不补位。管理员可在 Cloudflare D1 控制台只读核对下列候选。导出须在受限目录保存。

   ```sql
   WITH charges AS (
     SELECT t.*, ROW_NUMBER() OVER (PARTITION BY original ORDER BY purchased,id) AS seq
     FROM partner_transactions t WHERE environment='Production' AND trial=0 AND amount>0
   )
   SELECT a.code, c.original, c.id, c.product, c.purchased, c.amount, c.currency, c.revoked
   FROM charges c JOIN partner_attributions a ON c.original=a.original
   WHERE c.seq=1;
   ```
3. 交叉核对 Apple 全量销售记录、地区、交易日期、商品、原价、优惠及退款，记录为何能唯一匹配该笔首付。Worker 仅保存部分交易，不能只凭本地唯一候选推断归属。Apple 财务报告汇总销售，不提供可直接连接的原交易 ID。多个合理候选、多件汇总、财务调整、非美元或任何歧义，标为待核，暂缓入账。首位试点采用保守的单行单笔 USD 处理范围。
4. 在本机运行预览（参数依次为明细 TSV、行号、原交易 ID、首付交易 ID）。管理员凭据从 macOS 登录钥匙串读取。检查输出 preview 和 commissionMinor，再以相同参数追加 --record-verified-match 写入 eligible。出现冲突或 reversed 应人工查账；网络超时可用同一份证据原样重试。后台按签约费率计算，以美分向下取整。首付至少经过 30 天。

   ```sh
   python3 backend/partners/reconcile-first-payment.py REPORT.tsv ROW ORIGINAL_ID FIRST_PAID_ID
   ```
5. 留存佣金回执、计算结果和匹配证据。eligible 表示可结算。实际转账须另行约定付款方式和周期，并在付款前复核退款与既有付款记录。本工具不发送款项。无法唯一匹配的报表行不得以零收入核销，也不得以售价估算净收入。
