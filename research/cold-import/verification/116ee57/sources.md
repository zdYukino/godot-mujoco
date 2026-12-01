# 验收输入

- 候选提交 `116ee57eb8ff66cd26d8d7b393112e4381a50ad1`，历史项目基线 `c8d0286ce2c882c863c2b2a82f74b47629a10d29`。提交中的 `research/cold-import/README.md` 和 `cold_matrix.py` 定义五层夹具、独立目录和无延时导入命令。
- 当前主线兼容性快照 `799313444bae76635df798fcd6aa7782182a205e`，普通原生库沿用该主线已验收的构建。
- 官方 Godot 源码 `ed1daf0bf001b61586d9930840f2f1394092c079`。归档 SHA-256 `e607e9985e1c201bc9cdc1aec8a120f0c3f53b9603f1f828e2b748534a2471ef`，规范化源码树 `8cce5a783df3eb396336ecfb9331aaab0c172807`。
- 候选回移补丁 SHA-256 `efd555fbe9fcd3ad4caa02e485a4bdb2862c6b3bd7240f56af60b845c15999b3`。本轮固定此载荷。上游 PR 仍开启，当前头 `d019565396525d736cb327542562009b182d8ac9`，候选研究时的头为 `5017b3b63302c0e99497a93bd468f019401668bf`。 [Godot PR #123658](https://github.com/godotengine/godot/pull/123658)
- 隔离验收目录 `/tmp/gmj-cold-import.XwK8C1`。历史原生扩展使用 pinned godot-cpp `e83fd0904c13356ed1d4c3d09f8bb9132bdc6b77` 和 MuJoCo 3.16.0。
