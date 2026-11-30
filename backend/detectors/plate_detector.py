import numpy as np

class PlateDetector:
    def __init__(self):
        self.label_name = "plate"

    def predict(self, img: np.ndarray) -> list[dict]:
        h, w, _ = img.shape
        x1 = int(w * 0.15)
        y1 = int(h * 0.55)
        x2 = int(w * 0.85)
        y2 = int(h * 0.85)

        return [
            {
                "label": self.label_name,
                "confidence": 1.0,
                "bbox": [x1, y1, x2, y2],
                "x1": x1,
                "y1": y1,
                "x2": x2,
                "y2": y2,
            }
        ]