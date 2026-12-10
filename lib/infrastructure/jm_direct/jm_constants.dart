/// 禁漫移动端 API 协议常量，集中管理以便上游变更时单点更新。
/// 对照来源：JMComic-Crawler-Python `jm_config.py`。
abstract final class JmConstants {
  static const int scramble220980 = 220980;
  static const int scramble268850 = 268850;
  static const int scramble421926 = 421926;

  static const String appTokenSecret = '185Hcomic3PAPP7R';
  static const String appTokenSecret2 = '18comicAPPContent';
  static const String appDataSecret = '185Hcomic3PAPP7R';
  static const String apiDomainServerSecret = 'diosfjckwpqpdfjkvnqQjsik';
  static const String defaultAppVersion = '2.0.26';

  // 账号主机随版本发布，公共线路清单不能覆盖它。
  static const String authDomain = 'www.cdnutc.club';
  static const List<String> defaultApiDomains = <String>[
    authDomain,
    'www.cdnutc.cc',
    'www.cdngwc.net',
    'www.cdngwc.club',
  ];

  static const List<String> defaultImageDomains = <String>[
    'cdn-msp.jmapiproxy1.cc',
    'cdn-msp.jmapiproxy2.cc',
    'cdn-msp2.jmapiproxy2.cc',
    'cdn-msp3.jmapiproxy2.cc',
    'cdn-msp.jmapinodeudzn.net',
    'cdn-msp3.jmapinodeudzn.net',
  ];

  static const List<String> domainServerUrls = <String>[
    'https://rup4a04-c01.tos-ap-southeast-1.bytepluses.com/newsvr-2025.txt',
    'https://rup4a04-c02.tos-cn-hongkong.bytepluses.com/newsvr-2025.txt',
    'https://rup4a04-c03.tos-cn-beijing.bytepluses.com.cn/newsvr-2025.txt',
  ];

  static const String apiSetting = '/setting';
  static const String apiAlbum = '/album';
  static const String apiChapter = '/chapter';
  static const String apiScramble = '/chapter_view_template';
  static const String apiSearch = '/search';
  static const String apiLogin = '/login';
  static const String apiFavorite = '/favorite';

  static const Map<String, String> appHeadersTemplate = <String, String>{
    'Accept-Encoding': 'gzip, deflate',
    'user-agent':
        'Mozilla/5.0 (Linux; Android 9; V1938CT Build/PQ3A.190705.11211812; wv) '
            'AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 '
            'Chrome/91.0.4472.114 Safari/537.36',
  };

  static Map<String, String> imageHeaders(String apiDomain) => <String, String>{
        ...appHeadersTemplate,
        'Accept':
            'image/avif,image/webp,image/apng,image/svg+xml,image/*,*/*;q=0.8',
        'X-Requested-With': 'com.JMComic3.app',
        'Referer': 'https://$apiDomain',
        'Accept-Language': 'zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7',
      };
}
