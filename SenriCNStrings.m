// SenriCNStrings.m
// Senri 简体中文汉化词表（与 strings.tsv 一一对应，改词只改这里）
#import "SenriCNStrings.h"

NSDictionary<NSString *, NSString *> *SenriCNMap(void) {
    static NSDictionary *map;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        map = @{
            // —— 通知记录列表 ——
            @"notifications"                    : @"通知",
            @"no title."                        : @"无标题",
            @"you have a new message"           : @"你有新消息",
            @"notification details"             : @"通知详细信息",
            @"notification records"             : @"通知记录",
            @"no notifications."                : @"无通知",
            @"records"                          : @"记录",
            @"title"                            : @"标题",
            @"subtitle"                         : @"副标题",
            @"body"                             : @"内容",
            @"application"                      : @"应用程序",
            @"date"                             : @"日期",
            @"general"                          : @"常规",
            @"bundle id"                        : @"应用 ID",
            @"attachments"                      : @"附件",

            // —— 过滤 / 阻止名单 ——
            @"filter"                           : @"过滤",
            @"use filter"                       : @"启用过滤",
            @"app filter type"                  : @"程序过滤类型",
            @"add application"                  : @"添加程序",
            @"applications can be removed by swiping." : @"程序可以通过滑动删除。",
            @"exclude selected apps"            : @"排除选择的程序",
            @"only allow selected apps"         : @"仅允许选择的程序",
            @"select application"               : @"选择程序",
            @"user applications"                : @"用户程序",
            @"system applications"              : @"系统程序",

            // —— 排序 / 删除 ——
            @"sort by..."                       : @"排序",
            @"sort by…"                         : @"排序",
            @"remove..."                        : @"删除",
            @"remove…"                          : @"删除",
            @"remove"                           : @"移除",
            @"remove all"                       : @"删除所有",
            @"delete all"                       : @"全部删除",
            @"cancel"                           : @"取消",
            @"are you sure you want to remove all notification records?" : @"确定要移除所有通知记录吗？",
            @"this will delete all records as well as all attachments."  : @"此操作将删除全部记录以及所有附件。",

            // —— 复制菜单 ——
            @"copy title"                       : @"复制标题",
            @"copy subtitle"                    : @"复制副标题",
            @"copy body"                        : @"复制正文",

            // —— 报错 / 其它 ——
            @"failed to display image."         : @"图片显示失败。",
            @"unable to save image"             : @"无法保存图片。",
            @"wrote log successfully"           : @"日志写入成功",
        };
    });
    return map;
}
