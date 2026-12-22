---
layout: page
# The document title and meta description, i.e. the search result. The
# landing copy below is untouched by these.
title: "Keelhaven — 免费、加密的 Mac 备份，存到你自己的地方"
titleTemplate: false
description: "免费开源的 Mac 菜单栏备份工具：先在本机加密你挑的文件夹，再按计划备份到你自己的硬盘、NAS、S3 兼容存储桶或 SFTP 服务器。基于 restic。"
navbar: false
footer: false

# site/index.md 的简体中文版。结构与英文版逐段对应：改动英文文案时，
# 请同步这里（反之亦然）。中文不逐字直译，以读起来像中文为准。
# 所有组件文案都住在这份 frontmatter 里。
#
# 文案本身来自 design/README.md 的「Words」一节：每一节只讲一件事，一句话
# 能说完就只写一句，细节留给 FAQ；上面已经说过的，下面不再重复。
landing:
  # 支持邮箱只写在这一处。它是 keelhaven.app 上的 Cloudflare Email
  # Routing 别名，转发到真实邮箱，可随时改指向而不用动网站。
  contact: support@keelhaven.app
  # 仓库地址，导航图标和页脚的 GitHub 链接都读它。默认主题页面
  # （/zh/privacy、/zh/licenses）经由 config.mts 的 themeConfig.socialLinks
  # 另行携带。
  github: https://github.com/shenxianpeng/keelhaven
  cta: 下载
  # 非 Mac 设备上的导航按钮：DMG 在那里没用。
  ctaNotMac: ★ 点个 Star
  # 导航用短标签（FAQ 而非「常见问题」、「指南」而非「使用指南」），配合
  # 语言切换按钮才放得进 375px 的手机导航胶囊；页内区块标题和页脚仍用
  # 中文全称。FAQ 之后的几个页面以前只在页脚有入口。屏幕变窄时 `fold: 1`
  # 先收起，再轮到 `fold: 2`，手机上留下 FAQ 和两个页面——页内区块往下
  # 滚就到。
  nav:
    - { text: 怎么用, anchor: how, fold: 2 }
    - { text: 不锁定, anchor: open, fold: 2 }
    - { text: FAQ, anchor: faq }
    - { text: 指南, link: /zh/guides/ }
    - { text: 对比, link: /zh/compare }
    - { text: restic 用户, link: /zh/restic, fold: 1 }
  footer:
    tagline: 隐私优先的 Mac 备份，存到你自己的地方。
    versionNote: 公开测试版
    copyright: © shenxianpeng.
    groups:
      - title: 支持
        links:
          - { text: 邮件支持, mailto: true }
          - { text: 常见问题, anchor: faq }
          - { text: 在 X 上关注, href: "https://x.com/xianpengshen" }
      - title: 产品
        links:
          - { text: 怎么用, anchor: how }
          - { text: 使用指南, link: /zh/guides/ }
          - { text: 写给 restic 用户, link: /zh/restic }
          - { text: 和同类工具对比, link: /zh/compare }
          - { text: GitHub 源码, github: true }
      - title: 法律
        links:
          - { text: 隐私, link: /zh/privacy }
          - { text: 许可, link: /zh/licenses }
  # FlowDiagram.vue 的文案。README 里的 docs/assets/flow.png（由
  # design/materials.mjs 绘制）是同一张图的英文版——两处一起改。
  flow:
    mac:
      label: 你的 Mac
      title: 你挑的文件夹
      items: [文稿, 照片, 项目]
      more: …任何你选的文件夹
    app:
      sub: 住在你的菜单栏里
      items:
        - 用存在钥匙串里的密码加密
        - 只存上次之后变化的部分
        - 每隔几小时、每天或每周，按你定的时间跑
        - 定期校验仓库，默认每周一次
    arrows: [你的文件, 已加密]
    storage:
      label: 你自己的存储
      title: 你信得过的地方
      items:
        - { text: 外置硬盘或网络硬盘 }
        - { text: 兼容 S3 的存储桶, note: AWS · B2 · Wasabi · R2 · MinIO }
        - { text: 用 SFTP 连服务器或 NAS }
        - { text: restic REST server }
    notInPath:
      label: 路径上没有：
      items: [Keelhaven 的服务器, 账号, 遥测]
  # 演示动画的界面文案，取自 App 自带的简体中文本地化
  # （Keelhaven/Localizable.xcstrings），保证演示与真实应用一字不差。
  demo:
    ariaLabel: Keelhaven 菜单栏应用执行备份的动画演示：名为「文稿」的计划备份到外置硬盘，运行时先转圈等待备份引擎，随后显示一个小小的进度条和它的百分比，然后弹出「备份完成」通知。
    clock: 周一 9:41
    plan1Name: 文稿
    plan1Sched: 每天 9:00
    plan1StatusIdle: 2 小时前完成备份
    plan1StatusStarting: 正在备份…
    plan1StatusDone: 1 秒钟前完成备份
    plan2Name: 照片
    plan2Sched: 每 4 小时
    plan2Status: 26 分钟前完成备份
    backUpNow: 立即备份
    stop: 停止
    addPlan: 添加备份计划…
    startAtLogin: 开机时自动启动
    quit: 退出 Keelhaven
    notifTitle: 备份完成
    notifBody: 文稿：新增 12 个文件，共 48 MB。
---

<script setup>
import { computed } from 'vue'
import { useData } from 'vitepress'

const { frontmatter } = useData()
const releases = computed(
  () => `${frontmatter.value.landing.github}/releases/latest`
)
</script>

<!-- 下载按钮是活的：/latest.json 解析成功前指向 GitHub Releases 页，
     解析后换成 DMG 直链。 -->

<div class="kh-landing">

<LandingNav />

<!-- 深色带：首屏和三个承诺，导航浮在它上面。 -->
<div class="kh-band kh-band-night kh-hero-band">
<section id="top" class="kh-hero">
  <div class="kh-hero-copy">
    <p class="kh-hero-chip"><span aria-hidden="true"></span>公开测试版 · macOS 14 及以上</p>
    <!-- CJK 允许在任意字符间断行：两段各自 nowrap，换行只会落在「到」之后。
         中文不用斜体强调（中文字体没有真斜体，只会被机械地歪一下）。 -->
    <h1 class="kh-hero-title"><span style="white-space: nowrap">把 Mac 备份到</span><span style="white-space: nowrap">你自己的存储</span></h1>
    <p class="kh-hero-tagline">免费的菜单栏应用：先在 Mac 上加密你的文件夹，再按时间表备份到你自己的硬盘、存储桶或服务器。</p>
    <div class="kh-hero-actions">
      <DownloadButton label="下载 Mac 版" source="hero" :fallback-href="releases" />
      <CommandBlock
        command="brew install --cask shenxianpeng/tap/keelhaven"
        lead="或用 Homebrew 安装，不弹安全提示："
        copy-label="复制"
        copied-label="已复制"
      />
    </div>
  </div>
  <!-- MenuBarDemo 是弹窗界面的动画复刻，按 SwiftUI 源码绘制而非截图，
       保证展示的和应用实际拥有的一致。 -->
  <div class="kh-hero-demo"><MenuBarDemo /></div>
</section>
<ul class="kh-promises">
  <li>
    <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="5" y="11" width="14" height="9" rx="2"/><path d="M8 11V8a4 4 0 0 1 8 0v3"/></svg>
    <strong>在 Mac 上加密</strong>
    <span>钥匙只在你手里。</span>
  </li>
  <li>
    <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="4" y="5" width="16" height="6" rx="1.5"/><rect x="4" y="13" width="16" height="6" rx="1.5"/><path d="M8 8h.01M8 16h.01"/></svg>
    <strong>存在你选的地方</strong>
    <span>中间没有 Keelhaven 的服务器。</span>
  </li>
  <li>
    <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M20 15.5A8.5 8.5 0 1 1 8.5 4a6.8 6.8 0 0 0 11.5 11.5z"/></svg>
    <strong>有事才出声</strong>
    <span>只在需要你的时候才提醒。</span>
  </li>
</ul>
</div>

<LandingSection id="where" eyebrow="01 · 文件去哪儿" title="从你的 Mac 到你的存储，不经别处。">

<FlowDiagram />

</LandingSection>

<LandingSection id="how" band="sand" eyebrow="02 · 怎么用" title="决定三件事，剩下不用管">

<ol class="kh-steps">
  <li>
    <div class="kh-step-shot"><img src="/screenshots/wizard-zh.webp" alt="「新建备份计划」窗口，停在询问加密备份存到哪里的那一步。" width="720" height="800" loading="lazy"></div>
    <h3>1 · 建一个计划</h3>
    <p>文件夹、目的地、时间表。</p>
  </li>
  <li>
    <div class="kh-step-shot"><img src="/screenshots/menu-bar-zh.webp" alt="菜单栏弹窗里列着三个计划，每个都亮着绿点，显示时间表和上次备份时间。" width="720" height="997" loading="lazy"></div>
    <h3>2 · 让它自己跑</h3>
    <p>绿点亮着，说明上次备份成功了。</p>
  </li>
  <li>
    <div class="kh-step-shot"><img src="/screenshots/restore-zh.webp" alt="「恢复备份」窗口，按日期、文件数和大小列出快照。" width="720" height="557" loading="lazy"></div>
    <h3>3 · 恢复任意时间点</h3>
    <p>恢复到新文件夹，不覆盖任何文件。</p>
  </li>
</ol>

</LandingSection>

<LandingSection id="open" split band="night" eyebrow="03 · 不锁定" title="备份比应用活得久。">

  <p class="kh-lead">每个计划都是标准的 <a href="https://restic.net" target="_blank" rel="noopener">restic</a> 仓库。在任何 Mac 或 Linux 上都能恢复，装不装 Keelhaven 都一样。</p>
  <div class="kh-term">
    <div class="kh-term-bar" aria-hidden="true"><span></span><span></span><span></span></div>
    <pre><code><span class="kh-term-prompt">$ </span>restic -r sftp:you@nas.local:/backups \
    restore latest --target ~/Restored</code></pre>
  </div>

</LandingSection>

<LandingSection id="free" split eyebrow="04 · 定价" title="免费。这就是全部定价。">

<p class="kh-lead">GPLv3 开源。没有账号，没有订阅，没有遥测。</p>

<VoiceCard name="小弟调调" handle="@jaywcjlove" source="X" href="https://x.com/jaywcjlove/status/2096527566400352339">

无 Dock 图标，没有主窗口。选定文件夹、备份存储介质、定时策略，后台静默执行，出错才推送通知。密码仅保存在 macOS 钥匙串，生成标准 restic 仓库，脱离本软件也能用 restic 命令行恢复。

</VoiceCard>

</LandingSection>

<LandingSection id="voices" band="sand" eyebrow="05 · 用户评价" title="正在用它的人怎么说">

<div class="kh-voices">
<VoiceCard name="Mike" handle="@mike4president" source="GitHub" href="https://github.com/shenxianpeng/keelhaven/issues/105#issuecomment-7702400640" note="译自英文">

我也给几位家人装上了 Keelhaven。我们几台 Mac 共用一个仓库，去重已经省下了很多存储空间。这正是我用 ARQ Backup 时一直缺的。

</VoiceCard>
<VoiceCard name="Matt Washchuk" handle="@washchuk" source="GitHub" href="https://github.com/shenxianpeng/keelhaven/pull/97#issuecomment-7569395653" note="译自英文">

你做的这款应用太棒了，让我能换掉 Arq。

</VoiceCard>
<VoiceCard name="Mike" handle="@mike4president" source="GitHub" href="https://github.com/shenxianpeng/keelhaven/issues/105#issuecomment-7701165212" note="译自英文">

我特别喜欢它这么轻巧，在 Mac 后台安安静静地运行。

</VoiceCard>
</div>

</LandingSection>

<LandingSection id="faq" eyebrow="06 · 常见问题" title="不绕弯子的回答">

<FaqItem question="能取代时间机器（Time Machine）吗？">

不能，两个一起用。时间机器擅长把整台 Mac 恢复原样，用的是桌上那块硬盘；Keelhaven 管的是第二份副本：丢不起的那些文件夹，加密后放到别的地方。

</FaqItem>
<FaqItem question="macOS 说无法验证 Keelhaven，是出问题了吗？">

没出问题。Beta 版还没做 Apple 公证，macOS 对所有没法在线验证的应用都会弹这个警告。允许一次，同一版本就不会再问：

- **macOS 15（Sequoia）：** 先双击一次 Keelhaven，关掉警告；再打开**系统设置 › 隐私与安全性**，拉到底部，点**仍要打开**。
- **macOS 14（Sonoma）：** 在「应用程序」里右键点按 Keelhaven，选**打开**，再点一次**打开**。
- **偏好终端？** `xattr -d com.apple.quarantine /Applications/Keelhaven.app` 一条命令清掉隔离标记，连对话框都不会弹。

</FaqItem>
<FaqItem question="忘了仓库密码会怎样？">

备份就找不回来了，这是有意为之：仓库端到端加密，备用钥匙谁手里都没有，我们没有，你的存储服务商也没有。Keelhaven 把密码存在钥匙串里，过一道 Touch ID 随时能拷出来；最好也存一份进你的密码管理器。

</FaqItem>

<FaqMore label="更多问题">

<FaqItem question="文件怎么恢复回来？">

计划的 **⋯** 菜单里有 **恢复文件…**，它会列出这个计划的每一个快照（日期、文件数、大小，最新的在最上面），你挑一个时间点，再挑放到哪儿。它会恢复进一个以计划名和时刻命名的新文件夹，不覆盖你现在手上的任何文件，所以恢复这件事本身永远不会让你丢掉当前的版本。

不必整个恢复。点 **选择文件…** 可以打开你选的那个快照，按文件夹展开或按名称搜索，选中要的文件或文件夹，再点 **恢复选中的项目…**，就只恢复这些。（0.9.2 及以后的版本。）

这一切都不依赖 Keelhaven 还在：仓库是标准 restic 格式，在任何 Mac 或 Linux 上用 `restic restore` 一样能恢复。

</FaqItem>
<FaqItem question="免费的，会不会有什么套路？">

没有套路。Keelhaven 的备份引擎是 [restic](https://restic.net)，免费、开源、久经考验；Keelhaven 补上命令行工具留给用户自己操心的部分：定时真的会跑，密码放钥匙串、不落盘不进日志，菜单栏没事不吭声。它没有服务器要养，背后也没有公司，整个项目开源，不需要商业模式也能活下去。要是它在你的 Mac 上站住了脚，向朋友推荐一句，就是对它最好的支持。

</FaqItem>
<FaqItem question="会被 Keelhaven 锁定吗？">

不会。每个计划写入的都是标准 restic 仓库，在任何 Mac 或 Linux 上用开源的 restic 命令行就能列出、校验、恢复，不需要装 Keelhaven。哪天 Keelhaven 没了，你的备份还在。

</FaqItem>
<FaqItem question="Keelhaven 开源吗？">

开源，GPLv3，代码在 [GitHub](https://github.com/shenxianpeng/keelhaven)：想读、想审计、想自己编译、想 fork 都行。内置的 restic 引擎是 BSD 2-Clause 许可，两份声明见[许可页](/zh/licenses)。

</FaqItem>
<FaqItem question="别人能读到我的数据吗？">

读不到。所有内容上传前就在你的 Mac 上加密完成，仓库密码只在你的钥匙串里。没有服务器、没有账号、没有遥测，这个应用就算想发数据，也没有地方可发。

</FaqItem>
<FaqItem question="支持哪些备份目的地？">

挂在 Mac 上的外置硬盘或网络硬盘；任何兼容 S3 的存储桶（AWS、Backblaze B2、Wasabi、Cloudflare R2、MinIO）；用 SFTP 连自己的服务器或 NAS；以及你自己架设的 [restic REST server](https://github.com/restic/rest-server)。

</FaqItem>
<FaqItem question="我备份到 Backblaze B2，为什么删掉旧备份并没有腾出空间？">

因为 B2 不是删除，而是隐藏。Keelhaven 通过 B2 的 S3 兼容 API 访问它，而经由这个 API 删除对象，只会把旧版本标记为隐藏，并不会真正移除。隐藏的版本照样占用存储、照样出现在账单上，而且 `restic forget --prune` 再跑多少次也够不着它们——删除指令早就发出去了，它已经做完了这个 API 允许它做的事。

解法是存储桶上的一个设置，不在 Keelhaven 里。在 B2 存储桶的生命周期设置中选择 **Keep only the last version of the file**（只保留文件的最新版本）。这正是 [restic 官方文档](https://restic.readthedocs.io/en/stable/030_preparing_a_new_repo.html)对 B2 的建议，文档里也写明了之后会发生什么：文件的旧版本会被「隐藏」一天，然后由 B2 自动删除。

空间通常会在随后一两天内回来，而不是立刻。B2 按它自己的节奏执行生命周期规则，所以第二天早上看桶还没什么变化是正常的，并不代表规则没生效。

</FaqItem>
<FaqItem question="备份会一直涨下去吗？">

默认会，因为删你的数据这件事，Keelhaven 从不自作主张。每次运行加一个去重后的快照，只存变化的部分。

想让某个计划别再涨，**编辑计划 → 保留策略**里有三种停下来的办法。*保留一年*和*保留一个月*会把较旧的快照按每日、每周、每月逐级精简，越往前留得越稀。*保留固定份数的备份*更直接也更好算：只留最近 N 次，更早的一律删掉，不管它有多新，所以在一下午里连着备好几次，就可能把上个月整个挤掉——选它就是接受这笔账。

无论选哪种，空间都在备份完成后回收，每周最多清一次。仓库始终是标准 restic 格式，想自己用 `restic forget --prune` 按别的策略清，随时可以。

</FaqItem>
<FaqItem question="备份把我的上传带宽占满了，能限速吗？">

能。**编辑计划 → 高级**里有一项上传限速（KiB/秒），填上之后 restic 就不会再压过这个速度，第一次全量备份也不至于让你开会时卡到说不出话。同一处还能调低同时读取的文件数——机械移动硬盘上尤其值得，同时读多个文件只会让它反复寻道；也能调大打包大小，适合按请求次数计费的云存储。三项默认都是空的，留空就是 restic 出厂时的样子。

</FaqItem>
<FaqItem question="我怎么知道备份真的能用？">

备份失败或没跑完不会悄无声息，引擎报的错会立刻出现在菜单栏和系统通知里。硬盘没插或服务器连不上时，会在 5 分钟后重试，再过 15 分钟，之后每小时一次；硬盘一插上，马上就备份。Keelhaven 还会定期用 restic 自带的完整性检查验证仓库，默认每周一次，可按计划调整，每次还会随机抽取一部分已存的数据读回来核对，硬盘最多 5 GB，网络最多 1 GB；通过了就在计划行里安静记一条「已验证」，有问题才会吵你。当然，隔三差五真恢复一个文件出来，才是检验备份的金标准，用什么工具都一样。

</FaqItem>
<FaqItem question="备份失败，说有文件读不到，怎么办？">

这是 macOS 在保护你的文件，不是备份引擎出了问题。**桌面**、**文稿**、**下载**、iCloud 云盘以及资源库中的部分位置，在你授权之前对所有 App 都是关闭的——而这些恰好就是人们做第一个备份计划时会选的文件夹。Keelhaven 会把读不到的文件列出来，而不是丢一句笼统的失败；计划那一行还有个按钮，直接打开对应的设置面板。

一次性解决：打开 **系统设置 › 隐私与安全性 › 完全磁盘访问权限**，打开 Keelhaven 的开关——然后**退出并重新打开 Keelhaven**，再运行备份。macOS 只会把新授予的权限交给重新启动的进程（系统设置里的「退出并重新打开」按钮就是干这个的）。

**如果更新之后又出现，原因在这里。** macOS 把这项权限绑定在授权时的那个具体构建上。Keelhaven 的 beta 版本还没有 Developer ID 签名，所以每个新版本在它眼里都是另一个 App，权限需要重新给一次：用 **−** 按钮把 Keelhaven 移除，再从「应用程序」里重新添加，然后退出并重新打开。签名和公证之后这一步会消失；在那之前，一次发版就可能让它回来。

有一点值得知道：这次运行可能已经把能读到的内容存成了一个快照——restic 会先写下读得到的部分，再报告其余。这类快照在恢复窗口里会标注为**不完整**，所以不会出现「看着像备份好了、其实缺文件」的情况。

这也是它为什么是一个 App 而不是一个脚本。把这项权限交给一个 shell 脚本，等于交给你的终端——那扇门比一个 App 大得多。

</FaqItem>
<FaqItem question="还需要装别的东西吗？">

不用。Keelhaven 需要的都在应用包里，包括备份引擎：没有第二步安装，不依赖 Homebrew，也没有要你自己保持更新的组件。

</FaqItem>
<FaqItem question="能在终端安装吗？">

能，两种方式，装的都是下载按钮那个 DMG。有 Homebrew：`brew install --cask shenxianpeng/tap/keelhaven`，以后 `brew upgrade` 自动跟进新版本。没有：`curl -fsSL https://keelhaven.app/install.sh | bash` 下载最新版并拷进「应用程序」。[脚本](https://github.com/shenxianpeng/keelhaven/blob/main/site/public/install.sh)就一页 shell，不放心可以先看一遍。

</FaqItem>
<FaqItem question="怎么更新 Keelhaven？">

从 0.9.8 起，在应用里就能更新。Keelhaven 每天去 keelhaven.app 查一次，有新版本时，菜单栏面板里会多出一行提示。点它可以看到新版本并安装；也可以随时在 **关于 Keelhaven › 检查更新…** 里手动检查。不经你同意不会安装，正在备份的话，会等备份结束再装。每个更新都必须带有 Keelhaven 自己的签名，被篡改过的下载会被拒绝。

0.9.8 之前的版本没法自己更新：从这个页面再下载一次新版本，用 Homebrew 装的运行 `brew upgrade` 即可。另外，在发行版用上 Developer ID 签名之前，每次更新后 macOS 都会收回「完全磁盘访问权限」，需要按「备份失败，说有文件读不到，怎么办？」里说的重新给一次。

</FaqItem>
<FaqItem question="为什么不上 Mac App Store？">

App Store 要求应用跑在沙盒里，而备份引擎得读你指定的任意文件夹、连网络和 SSH。反过来，待在沙盒之外也意味着你可以给它「完全磁盘访问权限」——macOS 要求任何 App 读取桌面、文稿、下载之前必须先拿到的那项授权。Keelhaven 开着强化运行时（hardened runtime），只是不走商店；Beta 期间也还没公证，所以第一次打开要[多点一次确认](#faq)。

</FaqItem>

</FaqMore>

</LandingSection>

<div class="kh-band kh-band-night kh-cta">
<section class="kh-cta-inner">
  <img src="/favicon-180.png" alt="" width="88" height="88">
  <h2 class="kh-h2">设置一次，然后就可以忘了它。</h2>
  <DownloadButton label="下载 Mac 版" source="footer" :fallback-href="releases" />
  <p class="kh-cta-note">macOS 14 及以上 · Apple 芯片和 Intel</p>
</section>
</div>

<LandingFooter />

</div>
