-- 旧版 svip-grant 将会员写成识图权限。沿用授权主键、有效期、撤销状态和关联审计记录。
UPDATE entitlement_grants
SET entitlement_key = 'svip'
WHERE entitlement_key = 'ai_food_recognition';
