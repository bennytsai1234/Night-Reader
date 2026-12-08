"""改前改後並排頁的資料：兩邊的段落怎麼對起來、對照表怎麼轉成頁面上的表。

    python tool/frame_viewer/compare_test.py

只用標準函式庫：接影片要 ffmpeg，這裡只測掃錄影資料夾、配對與表格。
"""
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))

import compare


def write(root, name, test, label, frames=3):
    path = os.path.join(root, name)
    os.makedirs(path)
    with open(os.path.join(path, 'meta.json'), 'w', encoding='utf-8') as f:
        json.dump({'test': test, 'label': label, 'costs': [1.0] * frames}, f)


class PairTest(unittest.TestCase):
    def test_pairs_by_test_label_and_occurrence(self):
        with tempfile.TemporaryDirectory() as base, tempfile.TemporaryDirectory() as head:
            # 同一個測試裡同名的兩段照出現順序分開；只有一邊有的照樣列出。
            write(base, '001', 't', '開頁')
            write(base, '002', 't', '開頁')
            write(base, '003', 't', '只在改前')
            write(head, '001', 't', '開頁')
            write(head, '002', 't', '開頁')
            write(head, '003', 't', '只在改後')
            write(head, '004', 't', None)
            pairs = compare.pair(compare.segments(base), compare.segments(head))
            keys = [(key, left is not None, right is not None) for key, left, right in pairs]
            self.assertEqual(keys, [
                (('t', '開頁', 1), True, True),
                (('t', '開頁', 2), True, True),
                (('t', '只在改後', 1), False, True),
                (('t', '未命名（004）', 1), False, True),
                (('t', '只在改前', 1), True, False),
            ])

    def test_skips_folders_without_frames(self):
        with tempfile.TemporaryDirectory() as root:
            write(root, '001', 't', '空的', frames=0)
            os.makedirs(os.path.join(root, '002'))
            self.assertEqual(compare.segments(root), [])


class SummaryTest(unittest.TestCase):
    def test_markdown_table_and_notes(self):
        with tempfile.TemporaryDirectory() as root:
            path = os.path.join(root, 'summary.md')
            with open(path, 'w', encoding='utf-8') as f:
                f.write('改前 FRAME_ENV 加速關閉\n| 情境 | 幀 |\n|---|---|\n| 開頁 | 3 → 0 |\n')
            self.assertEqual(compare.parse_summary(path), {
                'notes': ['改前 FRAME_ENV 加速關閉'],
                'header': ['情境', '幀'],
                'rows': [['開頁', '3 → 0']],
            })

    def test_missing_summary(self):
        self.assertIsNone(compare.parse_summary(None))


if __name__ == '__main__':
    unittest.main()
