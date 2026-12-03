"""
根目录启动器统一日志配置：所有日志同时写入 logs/launcher-YYYY-MM-DD.log 并打印到终端。
"""
from __future__ import annotations

import logging
import sys
import time
from pathlib import Path

_SERVICE_NAME = "launcher"
_LOG_DIR = Path(__file__).resolve().parent / "logs"

_ORIGINAL_PRINT = print
_CONFIGURED = False

_ERROR_KEYWORDS = ("失败", "错误", "异常", "error", "failed", "exception", "❌")
_WARN_KEYWORDS = ("警告", "warn", "⚠️", "注意")


def _date_str() -> str:
    """返回本地日期字符串，避免解释器退出时 strftime 触发模块导入。"""
    now = time.localtime()
    return f"{now.tm_year:04d}-{now.tm_mon:02d}-{now.tm_mday:02d}"


class DailyFileHandler(logging.FileHandler):
    """按自然日切换日志文件，每天写入 {service}-{YYYY-MM-DD}.log。"""

    def __init__(self, log_dir: Path, service: str, encoding: str = "utf-8"):
        self._log_dir = Path(log_dir)
        self._service = service
        self._date = _date_str()
        super().__init__(self._path_for(self._date), mode="a", encoding=encoding)

    def _path_for(self, date_str: str) -> Path:
        return self._log_dir / f"{self._service}-{date_str}.log"

    def _switch_to(self, date_str: str) -> None:
        if date_str == self._date:
            return
        old_filename = self.baseFilename
        self.baseFilename = str(self._path_for(date_str).resolve())
        try:
            new_stream = self._open()
        except OSError:
            self.baseFilename = old_filename
            return
        if self.stream:
            self.stream.flush()
            self.stream.close()
        self.stream = new_stream
        self._date = date_str

    def emit(self, record):
        today = _date_str()
        if today != self._date:
            self.acquire()
            try:
                self._switch_to(today)
            finally:
                self.release()
        super().emit(record)


def setup_logging(level: int = logging.INFO) -> None:
    """初始化 root logger，重复调用无副作用。"""
    global _CONFIGURED
    if _CONFIGURED:
        return
    _CONFIGURED = True
    _LOG_DIR.mkdir(parents=True, exist_ok=True)

    root_logger = logging.getLogger()
    root_logger.setLevel(level)
    formatter = logging.Formatter(
        "%(asctime)s [%(levelname)s] %(name)s: %(message)s",
        datefmt="%Y-%m-%d %H:%M:%S",
    )

    console = logging.StreamHandler(sys.stdout)
    console.setFormatter(formatter)
    root_logger.addHandler(console)

    file_handler = DailyFileHandler(_LOG_DIR, _SERVICE_NAME)
    file_handler.setFormatter(formatter)
    root_logger.addHandler(file_handler)

    # 仅写文件的 logger：供 end/flush/file 等特殊 print 使用，避免终端重复输出
    file_only_logger = logging.getLogger("xiaobei.file_only")
    file_only_logger.setLevel(level)
    file_only_logger.propagate = False
    file_only_logger.addHandler(file_handler)


class PrintLogger:
    """兼容 print 调用方式的 logger，输出经 logging 写文件并同步终端。"""

    def __init__(self, name: str):
        setup_logging()
        self._logger = logging.getLogger(name)

    def info(self, *args, sep=" ", end="\n", file=None, flush=False, **kwargs):
        message = sep.join(str(arg) for arg in args)
        lowered = message.lower()
        if any(word in lowered for word in _ERROR_KEYWORDS):
            level = logging.ERROR
        elif any(word in lowered for word in _WARN_KEYWORDS):
            level = logging.WARNING
        else:
            level = logging.INFO
        if file is not None and file is not sys.stdout:
            logging.getLogger("xiaobei.file_only").log(level, message.rstrip("\n"))
            _ORIGINAL_PRINT(message, end=end, file=file, flush=flush)
        elif end != "\n" or flush:
            logging.getLogger("xiaobei.file_only").log(level, message.rstrip("\n"))
            _ORIGINAL_PRINT(message, end=end, flush=flush)
        else:
            self._logger.log(level, message.rstrip("\n"))

    def debug(self, message, *args):
        self._logger.debug(message, *args)

    def warning(self, message, *args):
        self._logger.warning(message, *args)

    def error(self, message, *args):
        self._logger.error(message, *args)

    def exception(self, message, *args):
        self._logger.exception(message, *args)


def get_logger(name: str) -> PrintLogger:
    return PrintLogger(name)
