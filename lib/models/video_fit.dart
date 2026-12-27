/// 短剧画幅。存储值独立于展示文案。
enum VideoFit {
  adaptive('auto', '自动适配'),
  contain('contain', '完整显示'),
  fillFrame('cover', '等比铺满');

  const VideoFit(this.storageName, this.label);
  final String storageName;
  final String label;
}
