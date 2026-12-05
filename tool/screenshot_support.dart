import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;

class Profile {
  const Profile(
    this.width,
    this.height,
    this.scale,
    this.label, {
    this.statusBar = true,
  });
  final int width, height;
  final double scale;
  final String label;
  final bool statusBar;
  int get appHeight => height - (statusBar ? 24 : 0);
  int get pixelWidth => (width * scale).round();
  int get pixelHeight => (height * scale).round();
}

const profiles = {
  'phoneScreenshots': Profile(450, 800, 2.4, 'Phone'),
  'sevenInchScreenshots': Profile(1440, 810, 4 / 3, '7-inch tablet'),
  'tenInchScreenshots': Profile(1280, 800, 2, '10-inch tablet'),
  'desktop': Profile(1600, 881, 1, 'Desktop', statusBar: false),
};
const themes = {'dark': 'Dark', 'light': 'Light', 'amoled': 'Black (AMOLED)'};
const storeNames = [
  'chart',
  'portfolio',
  'holdings',
  'trade-history',
  'benchmark-comparison',
  'buy-trade',
  'settings',
  'candlesticks',
];
const fullNames = [
  ...storeNames,
  'accounts',
  'add-trade',
  'add-cash',
  'cash-holdings',
  'manage-cash',
  'chart-one-month',
  'chart-six-months',
  'sell-trade',
  'historical-allocation',
  'chart-settings',
  'rolling-average',
];
Set<String> expectedNames(String theme) => theme == 'store'
    ? {for (var i = 1; i <= storeNames.length; i++) '${i}_en-US.png'}
    : {for (final name in fullNames) 'full-$name.png'};
Directory captureDirectory(Directory root, String theme, String profile) =>
    Directory(p.join(root.path, ifTheme(theme), profile));
String ifTheme(String theme) => switch (true) {
      _ when theme == 'store' => '',
      _ => theme == 'dark' ? 'full' : p.join('full', theme)
    };

void validatePng(List<int> bytes, Profile profile) {
  if (bytes.length < 26 ||
      bytes.length > 8 * 1024 * 1024 ||
      !const [137, 80, 78, 71, 13, 10, 26, 10]
          .asMap()
          .entries
          .every((e) => bytes[e.key] == e.value)) {
    throw FormatException('Invalid PNG or file size');
  }
  final header = ByteData.sublistView(Uint8List.fromList(bytes.sublist(0, 26)));
  if (header.getUint32(16) != profile.pixelWidth ||
      header.getUint32(20) != profile.pixelHeight ||
      bytes[24] != 8 ||
      bytes[25] != 2) {
    throw FormatException(
      'Invalid screenshot dimensions or RGB format: ${header.getUint32(16)}x${header.getUint32(20)}',
    );
  }
}

List<int> finishScreenshot(List<int> bytes, Profile profile) {
  final app = img.decodePng(Uint8List.fromList(bytes));
  if (app == null) throw const FormatException('Invalid browser PNG');
  final barHeight = profile.pixelHeight - app.height;
  if (app.width != profile.pixelWidth ||
      (barHeight - (profile.statusBar ? 24 * profile.scale : 0)).abs() > 1) {
    throw StateError(
      'Wrong browser viewport: ${app.width}x${app.height}, expected ${profile.pixelWidth}x${(profile.appHeight * profile.scale).round()}',
    );
  }
  final result = img.Image(
    width: profile.pixelWidth,
    height: profile.pixelHeight,
    numChannels: 3,
  );
  img.compositeImage(result, app, dstY: barHeight);
  if (profile.statusBar) {
    final pixel = app.getPixel(0, 0);
    final bg = img.ColorRgb8(pixel.r.toInt(), pixel.g.toInt(), pixel.b.toInt());
    final fg = pixel.r * .299 + pixel.g * .587 + pixel.b * .114 > 150
        ? img.ColorRgb8(32, 33, 36)
        : img.ColorRgb8(241, 243, 244);
    // Draw at 2x logical resolution and scale to the actual device pixels.
    final bar = img.Image(width: profile.width * 2, height: 48, numChannels: 3);
    img.fill(bar, color: bg);
    img.drawString(bar, '9:41', font: img.arial24, x: 32, y: 10, color: fg);
    final right = bar.width - 32;
    img.drawString(
      bar,
      '100%',
      font: img.arial24,
      x: right - 62,
      y: 10,
      color: fg,
    );
    final battery = right - 88;
    img.fillRect(
      bar,
      x1: battery + 6,
      y1: 8,
      x2: battery + 13,
      y2: 11,
      color: fg,
    );
    img.fillRect(
      bar,
      x1: battery + 2,
      y1: 12,
      x2: battery + 17,
      y2: 36,
      color: fg,
      radius: 3,
    );
    img.fillPolygon(
      bar,
      vertices: [
        img.Point(battery - 36, 36),
        img.Point(battery - 10, 10),
        img.Point(battery - 10, 36),
      ],
      color: fg,
    );
    img.fillPolygon(
      bar,
      vertices: [
        img.Point(battery - 76, 17),
        img.Point(battery - 68, 11),
        img.Point(battery - 52, 11),
        img.Point(battery - 44, 17),
        img.Point(battery - 60, 36),
      ],
      color: fg,
    );
    img.compositeImage(
      result,
      img.copyResize(
        bar,
        width: result.width,
        height: barHeight,
        interpolation: img.Interpolation.average,
      ),
    );
  }
  final encoded = img.encodePng(result);
  validatePng(encoded, profile);
  return encoded;
}

void buildGallery(Directory captures, Directory destination) {
  destination.parent.createSync(recursive: true);
  final staged = destination.parent.createTempSync('.gallery-');
  try {
    final sections = StringBuffer();
    for (final entry in profiles.entries) {
      final name = entry.key, profile = entry.value;
      sections.write('<section id="$name">');
      for (final theme in themes.keys) {
        final relative = theme == 'dark' ? name : '$theme/$name';
        final dir = Directory(p.join(staged.path, relative))
          ..createSync(recursive: true);
        final sorted = fullNames.toList()..sort();
        final files = [
          if (theme == 'dark')
            for (var i = 0; i < storeNames.length; i++)
              (
                File(
                  p.join(
                    captureDirectory(captures, 'store', name).path,
                    '${i + 1}_en-US.png',
                  ),
                ),
                '${(i + 1).toString().padLeft(2, '0')}-${storeNames[i]}.png'
              ),
          for (final shot in sorted)
            if (theme != 'dark' || !storeNames.contains(shot))
              (
                File(
                  p.join(
                    captureDirectory(captures, theme, name).path,
                    'full-$shot.png',
                  ),
                ),
                '$shot.png'
              ),
        ];
        sections.write(
          '<div data-panel="$theme"${theme == 'dark' ? '' : ' hidden'}><h2>${profile.label} · ${files.length} screenshots</h2><div class="screens $name">',
        );
        for (final (source, filename) in files) {
          validatePng(source.readAsBytesSync(), profile);
          source.copySync(p.join(dir.path, filename));
          final words = filename
              .replaceFirst(RegExp(r'^\d\d-'), '')
              .replaceAll('.png', '')
              .replaceAll('-', ' ');
          final title = const HtmlEscape()
              .convert(words[0].toUpperCase() + words.substring(1));
          final path = '$relative/$filename';
          sections.write(
            '<a href="$path"><img loading="lazy" src="$path" width="${profile.pixelWidth}" height="${profile.pixelHeight}" alt="$title"><span>$title</span></a>',
          );
        }
        sections.write('</div></div>');
      }
      sections.write('</section>');
    }
    final buttons = themes.entries
        .map(
          (e) =>
              '<button type="button" data-choice="${e.key}" aria-pressed="${e.key == 'dark'}">${e.value}</button>',
        )
        .join(' ');
    final links = profiles.entries
        .map((e) => '<a href="#${e.key}">${e.value.label}</a>')
        .join(' ');
    final template = File('tool/screenshot_gallery.html').readAsStringSync();
    File(p.join(staged.path, 'index.html')).writeAsStringSync(
      template
          .replaceFirst('<!--BUTTONS-->', buttons)
          .replaceFirst('<!--LINKS-->', links)
          .replaceFirst('<!--SECTIONS-->', sections.toString()),
    );
    if (destination.existsSync()) destination.deleteSync(recursive: true);
    staged.renameSync(destination.path);
  } finally {
    if (staged.existsSync()) staged.deleteSync(recursive: true);
  }
}
