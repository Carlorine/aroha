# 评分排行的数据

「动画评分排行」模块的数据由 [`Tools/build-ratings.mjs`](../Tools/build-ratings.mjs) 每天汇总一次，发布在 `aroha.win/data/ratings/`。应用只读这些文件，不直接访问评分网站，封面除外。计算规则都在 [`Tools/rating-score.mjs`](../Tools/rating-score.mjs)。

## 文件

| 文件 | 内容 |
|---|---|
| `index.json` | 更新时间、来源、有哪些文件、每一季有几部有综合分 |
| `2026.json` | 这一年四季的作品，每季一个列表 |
| `top.json` | Bangumi 排名前 200 的作品 |

每个列表的 `checked` 记着各来源最后一次读到的时间。每部作品有：

| 字段 | 含义 |
|---|---|
| `id` `title` `date` `type` `eps` `image` | 条目资料，取自 Bangumi |
| `scores` | 每个来源的 `[原始分, 评分人数]` |
| `common` | 每个来源换算到同一把尺子后的分数 |
| `total` | 综合分 |
| `apart` | 差距 |

没有的就不写，不补估计值。

## 来源

| 来源 | 怎么取 | 分制 | 至少多少人评分才计入 |
|---|---|---|---|
| Bangumi | 官方接口。名单也由它决定：有 Bangumi 排名的动画，每季最多 120 部 | 10 | 50 |
| AniList | 官方接口，按编号每次查 50 部 | 100 | 100 |
| MAL | 官方接口，需要仓库密钥 `MAL_CLIENT_ID`。没有密钥时用 Jikan | 10 | 100 |
| IMDb | 官方每日数据文件 | 10 | 100 |

- 每天更新当前和上一季，每周更新一次历史榜，另外每天轮流更新 4 个往年的季度。
- 每个来源各自独立。某一家取不到，或者结果比上次少了三成以上，就保留它上次的分数和日期，其他来源照常更新。
- 被网站拒绝一次，这次就不再问它。

## 怎样认定是同一部作品

只用编号对照表 [bangumi-data](https://github.com/bangumi-data/bangumi-data) 和 [BangumiExtLinker](https://github.com/Rhilip/BangumiExtLinker)（都是 CC BY 4.0），从不按标题猜。下面任何一种情况都不对应，那一家留空：

- 两份对照表给的编号不同。
- 一个编号对应了好几个 Bangumi 条目，而且不能凭类型和日期认出唯一的一个。IMDb 的编号只要重复就不用。
- AniList 写的 MAL 编号和对照表不同。
- 一边是剧场版，另一边是电视动画。
- 开播日期相差太多：电视动画 75 天，其他 200 天。两份对照表都给出同一个 AniList 编号，或 AniList 写的 MAL 编号也对得上时，放宽到 370 天，除非同系列有别的条目日期更近。
- IMDb 给整部剧打一个分，所以只用于电影和只有一季的剧。

## 综合分

1. **参照**：对每个来源，取它和 Bangumi 都有、并且两边人数都够的全部作品，两边的分数各自从低到高排好（都换成 10 分制）。这样的作品不足 300 部时，这个来源只显示原始分，不参与综合分。
2. **换算**：先看一个分数在自己那一列里排在什么位置，找到 Bangumi 同一位置的分数，再取各来源在这个位置的分数，求平均。所以「比九成作品高」在哪一家都换算成同一个数，打分松的网站不占便宜。
3. **综合分**：各来源换算后的平均数。至少要有两个来源，否则不排名。
4. **范围**：综合分不会高于最高的原始分，也不会低于最低的原始分（按 10 分制比较）。超出时取边界上的那个分数。汇总时逐部检查，有一部不符合就不发布。

排序和显示用的是同一个数，显示时保留一位小数。

## 差距

换算后最高分和最低分的差。只算评分人数不少于这个来源中位数的，免得几百人的评分排到前面。中位数写在 `index.json` 的 `firm`。

## 本机查看

```bash
node Tools/build-ratings.mjs /tmp/ratings            # 收集。中断后再运行一次，会接着往下读
node Tools/build-ratings.mjs /tmp/ratings --older 40 --from 2016
node Tools/build-ratings.mjs /tmp/ratings --score    # 改了规则以后重新计算，不联网
```

`--older` 是这次最多读几个往年的季度，`--from` 是最早到哪一年。

检查：

```bash
node Examples/check-ratings.mjs
node Examples/check-ratings-page.mjs
```
