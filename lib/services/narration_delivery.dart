/// Relative adjustments to the user's current engine settings.
enum SpeechMood {
  neutral('自然', 1, 1),
  automatic('随语句', 1, 1),
  lively('欢快', 1.08, 1.10),
  urgent('紧张', 1.15, 1.05),
  soft('轻柔', .91, .96),
  sad('低落', .86, .9);

  const SpeechMood(this.label, this.speed, this.pitch);
  final String label;
  final double speed, pitch;

  SpeechMood resolve(String text) {
    if (this != automatic) return this;
    if (RegExp('哭|泪|难过|伤心|对不起|再见').hasMatch(text)) return sad;
    if (RegExp('快跑|救命|危险|小心|来不及|住手').hasMatch(text)) return urgent;
    if (RegExp('哈哈|开心|太好了|笑|高兴|[!！]').hasMatch(text)) return lively;
    if (RegExp('嘘|悄悄|轻声|晚安|别怕|…').hasMatch(text)) return soft;
    return neutral;
  }
}

class RoleDelivery {
  const RoleDelivery({
    this.speed = 1,
    this.pitch = 1,
    this.volume = 1,
    this.mood = SpeechMood.neutral,
  });
  final double speed, pitch, volume;
  final SpeechMood mood;

  factory RoleDelivery.read(Map data) {
    double factor(String key, double min, double max) {
      final n = data[key];
      if (n is! num || !n.isFinite) return 1;
      return n.clamp(min, max).toDouble();
    }

    return RoleDelivery(
      speed: factor('speed', .6, 1.5),
      pitch: factor('pitch', .6, 1.5),
      volume: factor('volume', .2, 1),
      mood:
          SpeechMood.values.where((v) => v.name == data['mood']).firstOrNull ??
          SpeechMood.neutral,
    );
  }

  Map<String, Object> toJson() => {
    'speed': speed,
    'pitch': pitch,
    'volume': volume,
    'mood': mood.name,
  };

  Map<String, Object> parameters(
    String text, {
    required double rate,
    required double basePitch,
  }) {
    final tone = mood.resolve(text);
    return {
      'roleRate': (rate * speed * tone.speed).clamp(.5, 3.0),
      'rolePitch': (basePitch * pitch * tone.pitch).clamp(.5, 2.0),
      'roleVolume': volume,
    };
  }
}
