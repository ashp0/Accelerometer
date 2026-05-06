from typing import Any, Sequence

class PlotDataItem:
    def setData(
        self,
        x: Sequence[float] | None = None,
        y: Sequence[float] | None = None,
        *args: Any,
        **kwargs: Any,
    ) -> None: ...
    def setPen(self, *args: Any, **kwargs: Any) -> None: ...
    def setName(self, name: str | None) -> None: ...
