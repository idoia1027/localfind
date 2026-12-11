# 拾寻 · LocalFind

Apple 芯片 Mac 上的本地文件搜索工具，适用于 macOS 14 及以上版本。可以按文件名、正文、图片描述搜索，按文件格式、修改时间和位置筛选，并在 Finder 中打开结果。

## 构建

在装有 Xcode 命令行工具的 Mac 上运行：

```sh
bash build.sh
open build/LocalFind.app
```

脚本生成供本机使用的临时签名应用。关键词搜索可独立运行。语义搜索连接本机 Ollama 的 EmbeddingGemma 2 模型，使用前运行 `ollama pull embeddinggemma-2:440m`。首次索引完成后，可以用自然语言描述文档或图片。

## 本地数据

搜索索引保存在当前用户的 Application Support/LocalFind 目录。扫描支持的文件时会提取内容、建立索引。可在应用底部暂停，文件夹和搜索范围可在界面调整。

## 测试

运行 `bash test.sh` 验证筛选组合、移出优先索引和文件日期。测试使用临时目录和合成数据。
