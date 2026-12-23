import 'package:flutter/material.dart';

/// 主题的缺省色相、题材线索和明暗。原书名命中的具体意象优先于缓存标签。
enum SpineMotif {
  sakura(347, '樱花|櫻花|小市民|草莓|春日|春天|初恋|初戀|恋爱|戀愛|校园|校園|青春'),
  snow(207, '雪|冰封|冬天|寒冬|俄语|俄語'),
  maple(13, '枫|楓|红叶|紅葉|秋天'),
  sunflower(38, '向日葵|夏天|夏日|盛夏|青春|日常'),
  wisteria(264, '紫藤|藤花|花园|花園'),
  bamboo(154, '竹|武侠|武俠|剑客|劍客'),
  poppies(6, '花束|花海|花田|鲜花|鮮花'),
  lotus(179, '莲|蓮|荷花|池塘'),
  butterfly(309, '蝴蝶|羽化|妖精|奇幻|幻想'),
  ginkgo(43, '银杏|銀杏|落叶|落葉'),
  plane(196, '败犬|敗犬|败北女角|敗北女角|飞机|飛機|飞行|飛行|天空|校园|校園'),
  lighthouse(188, '灯塔|燈塔|海岸|海边|海邊'),
  sailboat(203, '帆|航海|海洋|海盗|海盜'),
  balloon(347, '气球|氣球|旅行|旅途|冒险|冒險'),
  train(215, '列车|列車|铁路|鐵路|铁道|鐵道|车站|車站|电车|電車'),
  windmill(167, '风车|風車|牧场|牧場|田园|田園|异世界|異世界'),
  torii(11, '鸟居|鳥居|神社|巫女|神明'),
  bridge(214, '桥|橋|河流|河畔|恋爱|戀愛|青春'),
  island(182, '岛|島|南国|南國'),
  koi(10, '金鱼|金魚|锦鲤|錦鯉|水族'),
  meteor(225, '流星|彗星|终末|終末|終局|终局|末日|星空', night: true),
  castle(342, '城堡|王国|王國|公主|王女|千金|骑士|騎士|奇幻|异世界|異世界', night: true),
  forest(168, '森林|丛林|叢林|树海|樹海|松林|异世界|異世界|冒险|冒險', night: true),
  magic(276, '魔法|魔女|魔术|魔術|魔导|魔導|魔王', night: true),
  saturn(238, '宇宙|星际|星際|星球|银河|銀河|科幻', night: true),
  city(221, '都市|城市|东京|東京|夜晚|暗部', night: true),
  lanterns(351, '灯笼|燈籠|灯火|燈火|夜市', night: true),
  fireworks(256, '烟花|煙花|花火|祭典|夏祭', night: true),
  aurora(209, '极光|極光|北极|北極|雪山', night: true),
  observatory(229, '星座|观星|觀星|天文|望远镜|望遠鏡', night: true),
  library(22, '图书|圖書|书店|書店|读书|讀書|文库|文庫|书架|書架|校园|校園|推理'),
  letter(344, '来信|來信|情书|情書|邮局|郵局|信件|书信|書信|恋爱|戀愛'),
  melody(245, '钢琴|鋼琴|音乐|音樂|乐队|樂隊|歌手|偶像'),
  cafe(19, '咖啡|红茶|紅茶|餐厅|餐廳|美食|料理|日常|治愈|治癒'),
  clock(190, '时钟|時鐘|钟塔|鐘塔|时间|時間|时光|時光|推理|侦探|偵探', night: true),
  umbrella(215, '梅雨|下雨|雨天|雨伞|雨傘|雨季');

  const SpineMotif(this.hue, this.keywords, {this.night = false});

  final double hue;
  final String keywords;
  final bool night;
}

final _cues = {for (final motif in SpineMotif.values) motif: motif.keywords.split('|')};

// 不使用运行时 hashCode，让同一文库编号在重启、换设备、调整排序后仍对应相同的图案。
int _seed(String aid) {
  var hash = 2166136261;
  for (final unit in aid.codeUnits) {
    hash = ((hash ^ unit) * 16777619) & 0xffffffff;
  }
  return hash;
}

SpineMotif? _match(String text, int seed) {
  if (text.isEmpty) return null;
  var longest = 0;
  final candidates = <SpineMotif>[];
  for (final entry in _cues.entries) {
    for (final word in entry.value) {
      if (word.length < longest || !text.contains(word)) continue;
      if (word.length > longest) {
        longest = word.length;
        candidates.clear();
      }
      if (candidates.lastOrNull != entry.key) candidates.add(entry.key);
    }
  }
  return candidates.isEmpty ? null : candidates[seed % candidates.length];
}

typedef SpineDesign = ({SpineMotif motif, int seed, double hue, bool dark});

SpineDesign spineDesign({required String aid, required String title, Iterable<String> tags = const [], Color? cover, bool dark = false}) {
  final seed = _seed(aid);
  final motif = _match(title, seed) ?? _match(tags.join(' '), seed) ?? SpineMotif.values[seed % SpineMotif.values.length];
  final hsl = cover == null ? null : HSLColor.fromColor(cover);
  // 主色缓存中的灰色封面也有约 0.12 的饱和度。缺色时保留主题的原色，按书号微调。
  var hue = hsl == null || hsl.saturation < 0.13 ? (motif.hue + (seed >> 8) % 29 - 14) % 360 : hsl.hue;
  // 雪景保留冰蓝，避免被封面肤色染成橙棕。其余题材允许同一图稿跟随封面换色。
  if (motif == SpineMotif.snow || motif == SpineMotif.aurora) {
    hue = motif.hue + ((hue - motif.hue + 540) % 360 - 180).clamp(-20.0, 25.0) * .65;
  }
  return (motif: motif, seed: seed, hue: hue, dark: dark);
}

extension SpineColors on SpineDesign {
  Color tone(double saturation, double lightness, [double shift = 0]) => HSLColor.fromAHSL(1, (hue + shift) % 360, saturation, lightness).toColor();
  Color get paper => motif.night ? tone(0.43, dark ? 0.19 : 0.245) : tone(0.64, dark ? 0.84 : 0.955);
  Color get ink => motif.night ? const Color(0xfffff5e2) : tone(0.50, 0.215);
  Color get accent {
    if (motif.night) return hue < 70 || hue > 300 ? const Color(0xffffd094) : const Color(0xffffc7df);
    final color = tone(0.68, 0.36, hue > 180 && hue < 245 ? 144 : -12);
    return color.computeLuminance() <= (dark ? 0.08 : 0.132) ? color : tone(0.68, dark ? 0.178 : 0.23, -12);
  }

  Color get base {
    if (motif.night) return tone(0.46, 0.18);
    final color = tone(0.58, 0.37);
    return color.computeLuminance() < 0.16 ? color : tone(0.62, 0.24);
  }
}
